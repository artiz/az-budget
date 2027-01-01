/// The capture paths:
/// * receipt photo (camera or a shared image) → OCR → parser → one entry to confirm;
/// * banking screenshot → OCR → LLM → review list;
/// * PDF (picked or shared): a statement → rows → review list; a shop's
///   digital receipt → text layer with positions → parser → one entry;
///   a PDF without a text layer (a banking app's transaction confirmation
///   saved as a picture) → its embedded images → OCR → LLM → review list.
/// * shared text → LLM → review list.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../app.dart';
import '../budget/receipt_to_entry.dart';
import '../import/document_templates.dart';
import '../import/exchange_rates.dart';
import '../import/openai_client.dart';
import '../import/pdf_images.dart';
import '../import/pdf_text.dart';
import '../import/statement_import.dart';
import '../import/statement_rows.dart';
import '../budget/budget_file.dart';
import '../l10n/app_localizations.dart';
import '../ocr/ocr_types.dart';
import '../ocr/receipt_ocr_ffi.dart';
import '../parser/receipt_parser.dart';
import 'entry_actions.dart';
import 'entry_sheet.dart';
import 'import_review_page.dart';
import 'model_picker.dart';
import 'receipt_camera_page.dart';

Future<void> scanReceipt(BuildContext context) async {
  final scope = AppScope.of(context);
  unawaited(scope.budget.sync());
  String? path;
  if (scope.settings.inAppCamera) {
    final outcome = await openReceiptCamera(context);
    if (!context.mounted) return;
    switch (outcome) {
      case null:
        return; // closed without a photo
      case CameraShot(path: final p):
        path = p;
      case CameraUnavailable():
        // No camera permission, no camera, or it failed to start: the
        // phone's camera app needs no permission of ours.
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(AppLocalizations.of(context).cameraUnavailable)));
    }
  }
  if (path == null) {
    final shot = await ImagePicker().pickImage(source: ImageSource.camera, imageQuality: 92);
    if (shot == null || !context.mounted) return;
    path = shot.path;
  }
  await _receiptFromPhoto(context, path);
}

Future<void> importScreenshot(BuildContext context) async {
  final shot = await ImagePicker().pickImage(source: ImageSource.gallery);
  if (shot == null || !context.mounted) return;
  final l = AppLocalizations.of(context);
  final text = await _withProgress<String?>(context, l.scanning, l.scanningHint, () async {
    final scope = AppScope.of(context);
    await scope.engine.ensureReady();
    await scope.budget.loadTemplates();
    return _ocrText(shot.path);
  });
  if (text == null || !context.mounted) return;
  await _importText(context, text, sourceDescription: l.sourceScreenshot);
}

/// The text of an image for templates and the model (see
/// [OcrResult.readingText]).
Future<String> _ocrText(String imagePath) async => (await ReceiptOcr.scanFile(imagePath)).result.readingText();

/// A PDF without a text layer: OCR of its embedded page images (JPEG),
/// empty when it has none.
Future<String> _ocrPdfImages(BuildContext context, String pdfPath) async {
  final images = PdfImages.jpegs(await File(pdfPath).readAsBytes());
  if (images.isEmpty || !context.mounted) return '';
  final scope = AppScope.of(context);
  await scope.engine.ensureReady();
  final dir = await getTemporaryDirectory();
  final parts = <String>[];
  for (var i = 0; i < images.length; i++) {
    final file = File(p.join(dir.path, 'pdf_image_${DateTime.now().millisecondsSinceEpoch}_$i.jpg'));
    await file.writeAsBytes(images[i].bytes, flush: true);
    try {
      parts.add(await _ocrText(file.path));
    } finally {
      try {
        await file.delete();
      } catch (_) {}
    }
  }
  return parts.join('\n\n');
}

Future<void> importStatement(BuildContext context) async {
  final scope = AppScope.of(context);
  final doc = await scope.budget.folder.pickDocument(const ['application/pdf']);
  if (doc == null || !context.mounted) return;
  final dir = await getTemporaryDirectory();
  final file = File(p.join(dir.path, 'statement_${DateTime.now().millisecondsSinceEpoch}.pdf'));
  await file.writeAsBytes(doc.bytes, flush: true);
  if (!context.mounted) return;
  try {
    await importPdfFile(context, file.path, name: doc.name);
  } finally {
    try {
      await file.delete();
    } catch (_) {}
  }
}

/// A PDF from the picker or the share sheet: a bank statement goes to the
/// review list, a digital receipt (e-bon) to the entry sheet, other text to
/// the model.
Future<void> importPdfFile(BuildContext context, String path, {required String name}) async {
  final scope = AppScope.of(context);
  final l = AppLocalizations.of(context);
  final read = await _withProgress<(String, OcrResult)?>(context, l.importRunning, l.importReadingPdf, () async {
    await scope.budget.loadTemplates();
    final text = await PdfText.extract(path);
    final lines = await PdfText.extractLines(path);
    return (text, lines);
  });
  if (read == null || !context.mounted) return;
  final (text, lines) = read;
  if (text.trim().length < 40 || lines.lines.isEmpty) {
    // No text layer: a picture saved as PDF (George's "Transaktion…").
    final scanned = await _withProgress<String>(context, l.scanning, l.scanningHint, () => _ocrPdfImages(context, path));
    if (!context.mounted) return;
    if (scanned == null || scanned.trim().length < 20) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(l.importNoText)));
      return;
    }
    await _importText(context, scanned, sourceDescription: name);
    return;
  }
  // A statement, or a payment document a template knows (before the
  // receipt parser: a payment check has a merchant and a total too).
  if (StatementRows.looksLikeStatement(text) || DocumentTemplate.readAny(scope.budget.templates, text) != null) {
    await _importText(context, text, sourceDescription: name);
    return;
  }
  final parsed = ReceiptParser().parse(lines);
  if (parsed.totalCents != null && parsed.merchant != null) {
    unawaited(scope.budget.sync());
    final draft = receiptToDraft(parsed, categories: scope.budget.categories, suggestions: scope.budget.suggestions, rules: scope.budget.file?.rules ?? const []);
    await _confirmReceipt(context, draft, sourcePath: path, extension: 'pdf');
    return;
  }
  await _importText(context, text, sourceDescription: name);
}

/// A shared image: the receipt scanner.
Future<void> receiptFromImageFile(BuildContext context, String path) async {
  unawaited(AppScope.of(context).budget.sync());
  await _receiptFromPhoto(context, path);
}

/// Shared text (a receipt pasted as text, a booking list): the model.
Future<void> importSharedText(BuildContext context, String text) async {
  final l = AppLocalizations.of(context);
  await AppScope.of(context).budget.loadTemplates();
  if (!context.mounted) return;
  await _importText(context, text, sourceDescription: l.sourceShared);
}

/// [retried]: the import already ran again with a model chosen after OpenAI
/// rejected the configured one; a second rejection is reported, not asked.
Future<void> _importText(BuildContext context, String text, {required String sourceDescription, bool retried = false}) async {
  final scope = AppScope.of(context);
  final l = AppLocalizations.of(context);
  final key = scope.settings.openAiApiKey;
  final budget = scope.budget;
  final hasKey = key != null && key.isNotEmpty;
  // Rows of a statement and documents a template knows are read without the
  // model; it only names the categories the file cannot, so the import
  // works without a key too.
  StatementImporter importerWith(List<BudgetEntry> existing) => StatementImporter(
        client: hasKey ? OpenAiClient(apiKey: key, model: scope.settings.openAiModel) : null,
        categories: budget.categories,
        existing: existing,
        rules: budget.file?.rules ?? const [],
        homeCurrency: currencyCodeFor(scope.settings.currencySymbol),
        templates: budget.templates,
      );
  if (!hasKey && !importerWith(const []).readsWithoutModel(text)) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(l.openAiKeyMissing)));
    return;
  }
  final hint = ValueNotifier<String>(l.importLlmHint(scope.settings.openAiModel));
  OpenAiModelUnavailableException? unavailable;
  final result = await _withProgress<StatementImportResult?>(
    context,
    l.importRunning,
    hint,
    () async {
      try {
        // Duplicates and learned categories come from every year the
        // statement touches, not only the loaded one: a 2026/2027 statement
        // read on New Year's Day matched nothing before.
        final existing = await budget.entriesForYears(StatementImporter.yearsToMatch(text, loadedYear: budget.year));
        return await importerWith(existing).import(
          text,
          sourceDescription: sourceDescription,
          onProgress: (done, total) {
            if (total > 1) hint.value = '${l.importLlmHint(scope.settings.openAiModel)} ${l.importPart(done + 1 > total ? total : done + 1, total)}';
          },
        );
      } on OpenAiModelUnavailableException catch (e) {
        if (retried) rethrow;
        unavailable = e;
        return null;
      }
    },
  );
  if (!context.mounted) return;
  final rejected = unavailable;
  if (rejected != null && hasKey) {
    // The model is gone (gpt-5-mini since 2026-12-11) or not open to this
    // key: propose one it can use, keep it, and run the import again.
    final model = await proposeReplacementModel(context, model: rejected.model, apiKey: key);
    if (model == null || !context.mounted) return;
    await scope.settings.setOpenAiModel(model);
    if (!context.mounted) return;
    return _importText(context, text, sourceDescription: sourceDescription, retried: true);
  }
  if (result == null) return;
  await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ImportReviewPage(result: result)));
}

Future<void> _receiptFromPhoto(BuildContext context, String sourcePath) async {
  final l = AppLocalizations.of(context);
  final scope = AppScope.of(context);
  final draft = await _withProgress<EntryDraft?>(context, l.scanning, l.scanningHint, () async {
    await scope.engine.ensureReady();
    final scan = await ReceiptOcr.scanFile(sourcePath);
    final parsed = ReceiptParser().parse(scan.result);
    return receiptToDraft(parsed, categories: scope.budget.categories, suggestions: scope.budget.suggestions, rules: scope.budget.file?.rules ?? const []);
  });
  if (draft == null || !context.mounted) return;
  await _confirmReceipt(context, draft, sourcePath: sourcePath, extension: 'jpg');
}

/// The entry sheet for a scanned receipt: one booking, or one per category
/// through "split". The receipt file goes to `Belege/<year>/` and its path
/// into every note (when that setting is on).
Future<void> _confirmReceipt(BuildContext context, EntryDraft draft, {required String sourcePath, required String extension}) async {
  final l = AppLocalizations.of(context);
  final scope = AppScope.of(context);
  final budget = scope.budget;

  String withReceipt(BudgetEntry e, String? link) {
    if (link == null) return e.note;
    final line = l.receiptLink(link);
    return e.note.isEmpty ? line : '${e.note}\n$line';
  }

  Future<String?> store(BudgetEntry first) async {
    try {
      final bytes = await File(sourcePath).readAsBytes();
      return await budget.storeReceiptPhoto(bytes, first.date, first.description, extension: extension);
    } catch (_) {
      return null; // the booking matters more than its attachment
    }
  }

  final entry = await showEntrySheet(
    context,
    budget: budget,
    draft: draft,
    title: l.receiptConfirm,
    onSplit: (entries) async {
      final link = await store(entries.first);
      for (final e in entries) {
        if (!context.mounted) return;
        await saveNewEntry(context, budget, e.copyWith(note: withReceipt(e, link)));
      }
    },
  );
  if (entry == null || !context.mounted) return;
  final link = await store(entry);
  if (!context.mounted) return;
  await saveNewEntry(context, budget, entry.copyWith(note: withReceipt(entry, link)));
}

/// Runs [work] behind a progress dialog; errors become a snackbar and null.
Future<T?> _withProgress<T>(BuildContext context, String title, Object hint, Future<T> Function() work) async {
  final hintListenable = hint is ValueNotifier<String> ? hint : ValueNotifier<String>(hint.toString());
  final l = AppLocalizations.of(context);
  final navigator = Navigator.of(context);
  final messenger = ScaffoldMessenger.of(context);
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => AlertDialog(
      title: Text(title),
      content: Row(
        children: [
          const CircularProgressIndicator(),
          const SizedBox(width: 20),
          Expanded(
            child: ValueListenableBuilder<String>(valueListenable: hintListenable, builder: (_, v, _) => Text(v)),
          ),
        ],
      ),
    ),
  );
  T? result;
  String? error;
  try {
    result = await work();
  } on OcrException catch (e) {
    error = e.message;
  } on OpenAiException catch (e) {
    error = e.message;
  } catch (e) {
    error = e.toString();
  }
  navigator.pop();
  if (error != null) {
    messenger.showSnackBar(SnackBar(content: Text(l.importFailed(error))));
    return null;
  }
  return result;
}

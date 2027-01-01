/// Bank statement / screenshot import.
///
/// docling.rs extracts the text (PDF text layer, or OCR of a screenshot), the
/// LLM turns it into `Buchungen` rows using the categories and the habits
/// found in the file, and the app marks what is already booked. Nothing is
/// written without the user's review.
library;

import '../budget/budget_file.dart';
import '../budget/entry_suggest.dart';
import 'document_templates.dart';
import 'template_learner.dart';
import 'exchange_rates.dart';
import 'openai_client.dart';
import 'statement_rows.dart';

/// A row proposed by the model, before review.
class ProposedEntry {
  ProposedEntry({
    required this.entry,
    required this.confidence,
    this.alternatives = const [],
    this.question,
    this.skipReason,
    this.duplicateOf,
    this.sourceLine = '',
    this.foreignAmount,
    this.foreignCurrency,
    this.amountMissing = false,
  });

  BudgetEntry entry;

  /// 0..1 from the model.
  final double confidence;

  /// Other plausible categories when the model is unsure.
  final List<String> alternatives;

  /// A short question for the user when the model could not decide.
  final String? question;

  /// Set when the model thinks the line is not a booking (ATM, own transfer).
  final String? skipReason;

  /// An existing entry with the same amount and a close date.
  BudgetEntry? duplicateOf;
  final String sourceLine;

  /// The amount as the document shows it, when that is another currency
  /// than the budget's (a payment in BYN); [entry] then has it converted.
  final double? foreignAmount;
  final String? foreignCurrency;

  /// No exchange rate could be found: the amount must be typed in review.
  bool amountMissing;

  bool get isDuplicate => duplicateOf != null;
  bool get needsReview => question != null || confidence < 0.6 || alternatives.isNotEmpty || amountMissing;

  /// Selected for import by default?
  bool get defaultSelected => !isDuplicate && skipReason == null && !amountMissing;

  ProposedEntry copyWith({BudgetEntry? entry, String? question, bool? amountMissing}) => ProposedEntry(
    entry: entry ?? this.entry,
    confidence: confidence,
    alternatives: alternatives,
    question: question ?? this.question,
    skipReason: skipReason,
    duplicateOf: duplicateOf,
    sourceLine: sourceLine,
    foreignAmount: foreignAmount,
    foreignCurrency: foreignCurrency,
    amountMissing: amountMissing ?? this.amountMissing,
  );
}

class StatementImportResult {
  const StatementImportResult({required this.proposals, required this.sourceDescription, this.notes = '', this.learnFrom, this.templateId});
  final List<ProposedEntry> proposals;
  final String sourceDescription;
  final String notes;

  /// The text of a single payment document the model read and no template
  /// knows: once the owner confirms its row, a template can be learned from
  /// it (TemplateLearner). Null for statements and template reads.
  final String? learnFrom;

  /// The template that read the document, when one did.
  final String? templateId;
}

class StatementImporter {
  StatementImporter({
    required this.client,
    required this.categories,
    required this.existing,
    DateTime? now,
    this.ownNames = const [],
    this.rules = const [],
    this.homeCurrency = 'EUR',
    ExchangeRates? rates,
    this.templates = builtInTemplates,
  }) : _now = now ?? DateTime.now(),
       _rates = rates ?? ExchangeRates(),
       _suggest = EntrySuggestions(existing, now: now);

  /// The budget's currency (ISO code); bookings in another one are converted.
  final String homeCurrency;

  /// Formats of single payment documents read without the model (built in
  /// plus the folder's `Vorlagen/`).
  final List<DocumentTemplate> templates;

  /// The text is a known single payment document or a statement with rows:
  /// both are read without the model (it only names unknown categories).
  /// The years whose bookings an import of [text] is compared with: the
  /// years of the statement's dates, the loaded year, and the year before it
  /// (a December statement read in January; the category history of the
  /// past year when the new file is still empty).
  static Set<int> yearsToMatch(String text, {int? loadedYear}) => {
        for (final b in StatementRows.parse(text)) b.date.year,
        if (loadedYear != null) ...[loadedYear, loadedYear - 1],
      };

  bool readsWithoutModel(String text) => _readTemplate(text) != null || StatementRows.looksLikeStatement(text);

  /// A template's booking from [text]. Learned templates are left out for
  /// a statement: they were learned from one payment and may share its
  /// labels.
  TemplateBooking? _readTemplate(String text) {
    final statement = StatementRows.looksLikeStatement(text);
    return DocumentTemplate.readAny(templates.where((t) => !statement || !TemplateLearner.isLearned(t)), text);
  }
  final ExchangeRates _rates;

  /// Null when no API key is set: rows are still read, unknown categories
  /// are left for the review screen.
  final OpenAiClient? client;

  /// Account owners (transfers between them are skipped).
  final List<String> ownNames;

  /// The file's `Regeln`, checked before the history and the model.
  final List<BudgetRule> rules;
  final List<BudgetCategory> categories;

  /// Entries already in the file (plus pending), for examples and dedupe.
  final List<BudgetEntry> existing;
  final DateTime _now;
  final EntrySuggestions _suggest;

  static const int maxChars = 60000;

  /// Long statements go to the model in pieces of about this size (split at
  /// line ends): shorter requests, less to lose when a mobile connection
  /// drops, and the model stays accurate.
  static const int chunkChars = 7000;

  /// Build the prompts (exposed for tests).
  String systemPrompt() {
    final buf = StringBuffer();
    buf.writeln('You convert bank statements, credit card statements and banking-app screenshots into rows of a household budget spreadsheet.');
    buf.writeln(
      'Return every booking as a row with: date (YYYY-MM-DD, the booking/value date), category (exactly one of the names below), '
      'description (short, the merchant or purpose as the owner would write it: "Spar", "Miete", "Netflix", a person name for pocket money), '
      'amount (2 decimals) and currency (ISO code of that amount), note (optional: card, reference, a foreign amount the bank converted), confidence (0..1), '
      'alternatives (other plausible categories when unsure, else empty), question (one short question for the owner when you cannot decide, else empty string), '
      'skip_reason (non-empty when the line is NOT a booking of this budget, see rules).',
    );
    buf.writeln();
    buf.writeln(
      'Amounts: the budget is kept in $homeCurrency. Give the amount the account was charged in $homeCurrency when the text shows it '
      '(a card payment abroad: the $homeCurrency amount, the foreign one goes to the note). When the text shows only another currency '
      '(a payment in BYN, USD…), give that amount with its currency code; the app converts it. Never convert amounts yourself.',
    );
    buf.writeln(
      'The text can also be ONE payment confirmation instead of a statement: a banking app\'s transaction printout '
      '(Erste/George "Transaktion", "Diese Transaktion wurde gebucht"), a payment check ("карт-чек", ERIP, "Детали платежа"). '
      'Then return exactly one row: the booking date, the amount, the payee or service as the owner would write it; '
      'ignore IBANs, BIC, references, card numbers, the owner\'s own name and "printed on" dates.',
    );
    buf.writeln('Sign convention: expenses are POSITIVE numbers, income (salary, refunds, cashback, Kindergeld, AMS, interest) is NEGATIVE and uses the income category.');
    buf.writeln('Rules:');
    buf.writeln('- Credit card statement payments ("Kreditkartenrechnung", "Zuzahlung Kreditkarte") use the transfer category for credit cards if one exists, positive amount.');
    buf.writeln('- Cash withdrawals (ATM, Bankomat, AUTOMAT) are not bookings: skip_reason "cash withdrawal".');
    buf.writeln(
      '- Transfers between the owner\'s own accounts (savings, "transfer between my accounts", the same person name as the account owner, business account "Privateinlage") are not bookings: skip_reason "own transfer".',
    );
    buf.writeln('- Transfers to family members: use the pocket-money/children category if the file has one; if unsure set a question.');
    buf.writeln('- Account fees and bank charges go to the bank-fees category; their refunds ("Bonus Kontoführung") are income.');
    buf.writeln('- Keep every booking, do not merge lines. Ignore running balances, headers, footers and page numbers.');
    buf.writeln('- Dates: if the statement shows day.month.year use that; keep the year from the statement.');
    buf.writeln();
    buf.writeln('Categories (name — type — hint — examples of descriptions already used):');
    for (final c in categories) {
      final examples = _suggest.descriptions(c.name, limit: 8).map((d) => d.description).join(', ');
      final type = switch (c.type) {
        CategoryType.income => 'income',
        CategoryType.transfer => 'transfer (not an expense)',
        CategoryType.expense => 'expense',
      };
      buf.writeln('- ${c.name} — $type${c.hint.isEmpty ? '' : ' — ${c.hint}'}${examples.isEmpty ? '' : ' — e.g. $examples'}');
    }
    return buf.toString();
  }

  static Map<String, dynamic> schema() => {
    'type': 'object',
    'additionalProperties': false,
    'properties': {
      'rows': {
        'type': 'array',
        'items': {
          'type': 'object',
          'additionalProperties': false,
          'properties': {
            'date': {'type': 'string'},
            'category': {'type': 'string'},
            'description': {'type': 'string'},
            'amount': {'type': 'number'},
            'currency': {'type': 'string'},
            'note': {'type': 'string'},
            'confidence': {'type': 'number'},
            'alternatives': {
              'type': 'array',
              'items': {'type': 'string'},
            },
            'question': {'type': 'string'},
            'skip_reason': {'type': 'string'},
            'source': {'type': 'string'},
          },
          'required': ['date', 'category', 'description', 'amount', 'currency', 'note', 'confidence', 'alternatives', 'question', 'skip_reason', 'source'],
        },
      },
      'notes': {'type': 'string'},
    },
    'required': ['rows', 'notes'],
  };

  /// Statement text → proposals. A statement with recognisable rows is read
  /// deterministically (dates and amounts exact), the model only names the
  /// categories the file's history cannot; free text (screenshots) goes to
  /// the model as a whole.
  Future<StatementImportResult> import(String text, {required String sourceDescription, void Function(int done, int total)? onProgress}) async {
    var body = text.trim();
    if (body.isEmpty) throw OpenAiException('no text to import');
    // A known single payment document (George "Transaktion", a payment check).
    final single = _readTemplate(body);
    if (single != null) return _importSingle(single, sourceDescription: sourceDescription, onProgress: onProgress);
    if (StatementRows.looksLikeStatement(body)) {
      return _importRows(body, sourceDescription: sourceDescription, onProgress: onProgress);
    }
    final c = client;
    if (c == null) throw OpenAiException('no API key: free text needs the model');
    if (body.length > maxChars) body = body.substring(0, maxChars);
    final chunks = splitChunks(body, chunkChars);
    final system = systemPrompt();
    final rows = <dynamic>[];
    final notes = <String>[];
    for (var i = 0; i < chunks.length; i++) {
      onProgress?.call(i, chunks.length);
      final part = chunks.length == 1 ? '' : ' (part ${i + 1} of ${chunks.length}; the other parts are handled separately, do not comment on missing context)';
      final json = await c.completeJson(
        system: system,
        user: 'Today is ${_now.toIso8601String().substring(0, 10)}. Source: $sourceDescription$part.\n\n${chunks[i]}',
        schema: schema(),
        schemaName: 'budget_rows',
      );
      rows.addAll(json['rows'] as List<dynamic>? ?? const []);
      final n = (json['notes'] as String?)?.trim() ?? '';
      if (n.isNotEmpty) notes.add(n);
    }
    onProgress?.call(chunks.length, chunks.length);
    var result = parseResponse({'rows': rows, 'notes': notes.join(' ')}, sourceDescription: sourceDescription);
    if (result.proposals.any((p) => p.foreignCurrency != null)) {
      await convertForeign(result.proposals);
      markDuplicates(result.proposals, existing);
    }
    // One payment in a short document of a format no template claims (a
    // known format whose field OCR lost is not learned again).
    if (result.proposals.length == 1 && result.proposals.single.skipReason == null && body.length <= TemplateLearner.maxChars && !templates.any((t) => t.matches(body))) {
      result = StatementImportResult(proposals: result.proposals, sourceDescription: result.sourceDescription, notes: result.notes, learnFrom: body);
    }
    return result;
  }

  /// One booking read by a template. The category comes from the file's
  /// rules and history, the model is asked only when both are silent and a
  /// key is set; another currency is converted like a model's row.
  Future<StatementImportResult> _importSingle(TemplateBooking b, {required String sourceDescription, void Function(int done, int total)? onProgress}) async {
    final income = b.amount > 0;
    final text = [b.payee, b.purpose].where((s) => s.isNotEmpty).join('\n');
    final rule = BudgetRule.firstMatch(rules, text);
    final ruleCategory = rule != null && categories.any((c) => c.name == rule.category) ? rule.category : null;
    final incomeCategory = categories.where((c) => c.isIncome).firstOrNull?.name;
    final learned = ruleCategory ?? _suggest.categoryFor(b.payee);
    final fallback = income ? (incomeCategory ?? categories.first.name) : (_suggest.categoriesByUse(categories.where((c) => c.isExpense).map((c) => c.name)).firstOrNull ?? categories.first.name);
    final category = learned ?? fallback;
    final description = rule != null && rule.description.isNotEmpty ? rule.description : b.payee;
    final isIncomeCategory = categories.any((c) => c.name == category && c.isIncome);
    final abs = (b.amount.abs() * 100).round() / 100;
    final signed = isIncomeCategory || (income && !categories.any((c) => c.name == category)) ? -abs : abs;
    final currency = b.currency ?? homeCurrency;
    final foreign = currency == homeCurrency ? null : signed;
    var proposal = ProposedEntry(
      entry: BudgetEntry(date: b.date, category: category, description: description, amount: signed, note: b.purpose == b.payee ? '' : b.purpose),
      confidence: learned != null ? 0.9 : 0.3,
      question: learned != null || income ? null : 'Kategorie?',
      sourceLine: text,
      foreignAmount: foreign,
      foreignCurrency: foreign == null ? null : currency,
    );
    var notes = 'template ${b.templateId}';
    final c = client;
    if (learned == null && !income && c != null) {
      onProgress?.call(0, 1);
      try {
        final g = (await categorize([proposal]))[proposal.sourceLine + proposal.entry.description];
        if (g != null) {
          proposal = ProposedEntry(
            entry: proposal.entry.copyWith(category: g.$1),
            confidence: g.$2,
            alternatives: g.$3,
            question: g.$2 < 0.6 ? 'Kategorie?' : null,
            sourceLine: proposal.sourceLine,
            foreignAmount: proposal.foreignAmount,
            foreignCurrency: proposal.foreignCurrency,
          );
          notes = '$notes, category from the model';
        }
      } on OpenAiModelUnavailableException {
        // Not a passing failure: every import would lose its categories until
        // the model is changed, so the caller proposes another one.
        rethrow;
      } on OpenAiException catch (e) {
        notes = '$notes, model unavailable (${e.message})';
      }
      onProgress?.call(1, 1);
    }
    final proposals = [proposal];
    await convertForeign(proposals);
    markDuplicates(proposals, existing);
    return StatementImportResult(proposals: proposals, sourceDescription: sourceDescription, notes: notes, templateId: b.templateId);
  }

  /// Bookings in another currency get the official rate of their day
  /// ([ExchangeRates]): the amount converted, the original and the rate in
  /// the note, and a question so the review shows it. Without a rate the
  /// amount is left at 0 for the user to type, and the row unselected.
  Future<void> convertForeign(List<ProposedEntry> proposals) async {
    for (var i = 0; i < proposals.length; i++) {
      final p = proposals[i];
      final cur = p.foreignCurrency;
      final foreign = p.foreignAmount;
      if (cur == null || foreign == null) continue;
      final shown = '${_plain(foreign.abs())} $cur';
      try {
        final r = await _rates.rate(cur, homeCurrency, p.entry.date);
        final converted = (foreign * r.rate * 100).round() / 100;
        final rateText = '1 $homeCurrency = ${_plain(1 / r.rate, digits: 4)} $cur (${r.source})';
        proposals[i] = p.copyWith(
          entry: p.entry.copyWith(amount: converted, note: _joinNote(p.entry.note, '$shown · $rateText')),
          question: '$shown → $homeCurrency',
        );
      } on ExchangeRateException {
        proposals[i] = p.copyWith(
          entry: p.entry.copyWith(amount: 0, note: _joinNote(p.entry.note, shown)),
          question: '$homeCurrency? ($shown)',
          amountMissing: true,
        );
      }
    }
  }

  static String _joinNote(String note, String add) => note.isEmpty ? add : (note.contains(add) ? note : '$note; $add');

  /// 180 → "180", 54.5 → "54,50", 3.29834 → "3,2983" (digits for rates).
  static String _plain(double v, {int digits = 2}) {
    if (digits == 2 && v == v.roundToDouble()) return v.toInt().toString();
    return v.toStringAsFixed(digits).replaceAll('.', ',');
  }

  Future<StatementImportResult> _importRows(String body, {required String sourceDescription, void Function(int done, int total)? onProgress}) async {
    final bookings = StatementRows.parse(body);
    final classifier = StatementRowClassifier(categories: categories, existing: existing, ownNames: ownNames, rules: rules);
    final unknown = <int>[];
    final proposals = classifier.propose(bookings, unknown: unknown);
    var notes = '${bookings.length} rows';
    final c = client;
    if (c != null && unknown.isNotEmpty) {
      onProgress?.call(0, 1);
      try {
        final guessed = await categorize([for (final i in unknown) proposals[i]]);
        for (final i in unknown) {
          final g = guessed[proposals[i].sourceLine + proposals[i].entry.description];
          if (g == null) continue;
          final p = proposals[i];
          final cat = categories.where((x) => x.name == g.$1).firstOrNull;
          if (cat == null) continue;
          final abs = p.entry.amount.abs();
          proposals[i] = ProposedEntry(
            entry: p.entry.copyWith(category: cat.name, amount: cat.isIncome ? -abs : abs),
            confidence: g.$2,
            alternatives: g.$3,
            question: g.$2 < 0.6 ? 'Kategorie?' : null,
            skipReason: p.skipReason,
            sourceLine: p.sourceLine,
          );
        }
        notes = '$notes, ${unknown.length} categories from the model';
      } on OpenAiModelUnavailableException {
        // Not a passing failure: every import would lose its categories until
        // the model is changed, so the caller proposes another one.
        rethrow;
      } on OpenAiException catch (e) {
        notes = '$notes, model unavailable (${e.message}); ${unknown.length} rows need a category';
      }
      onProgress?.call(1, 1);
    } else if (unknown.isNotEmpty) {
      notes = '$notes, ${unknown.length} rows need a category';
    }
    markDuplicates(proposals, existing);
    return StatementImportResult(proposals: proposals, sourceDescription: sourceDescription, notes: notes);
  }

  static Map<String, dynamic> categorySchema() => {
    'type': 'object',
    'additionalProperties': false,
    'properties': {
      'rows': {
        'type': 'array',
        'items': {
          'type': 'object',
          'additionalProperties': false,
          'properties': {
            'id': {'type': 'integer'},
            'category': {'type': 'string'},
            'confidence': {'type': 'number'},
            'alternatives': {
              'type': 'array',
              'items': {'type': 'string'},
            },
          },
          'required': ['id', 'category', 'confidence', 'alternatives'],
        },
      },
    },
    'required': ['rows'],
  };

  /// Ask the model only for categories of the given proposals. Returns
  /// (category, confidence, alternatives) keyed by sourceLine+description.
  Future<Map<String, (String, double, List<String>)>> categorize(List<ProposedEntry> rows) async {
    final c = client;
    if (c == null || rows.isEmpty) return const {};
    final names = categories.map((x) => x.name).toList();
    final buf = StringBuffer();
    buf.writeln('Assign each booking to exactly one of these categories (names verbatim):');
    for (final cat in categories) {
      final examples = _suggest.descriptions(cat.name, limit: 6).map((d) => d.description).join(', ');
      buf.writeln('- ${cat.name}${cat.hint.isEmpty ? '' : ' — ${cat.hint}'}${examples.isEmpty ? '' : ' — e.g. $examples'}');
    }
    buf.writeln();
    buf.writeln('Bookings (id: merchant/purpose | amount | raw statement line):');
    for (var i = 0; i < rows.length; i++) {
      final p = rows[i];
      buf.writeln('$i: ${p.entry.description} | ${p.entry.amount.abs().toStringAsFixed(2)} | ${p.sourceLine}');
    }
    final json = await c.completeJson(
      system: 'You categorise household bookings from an Austrian bank statement. Reply with the category name exactly as given, a confidence 0..1, and up to two alternative categories when unsure.',
      user: buf.toString(),
      schema: categorySchema(),
      schemaName: 'categories',
    );
    final out = <String, (String, double, List<String>)>{};
    for (final r in (json['rows'] as List<dynamic>? ?? const [])) {
      final m = r as Map<String, dynamic>;
      final id = (m['id'] as num?)?.toInt();
      if (id == null || id < 0 || id >= rows.length) continue;
      final cat = m['category'] as String?;
      if (cat == null || !names.contains(cat)) continue;
      final alts = [
        for (final a in (m['alternatives'] as List<dynamic>? ?? const []))
          if (a is String && names.contains(a) && a != cat) a,
      ];
      final p = rows[id];
      out[p.sourceLine + p.entry.description] = (cat, ((m['confidence'] as num?) ?? 0.5).toDouble().clamp(0, 1).toDouble(), alts);
    }
    return out;
  }

  /// Split at line ends into pieces of at most [size] chars (a single
  /// longer line is kept whole).
  static List<String> splitChunks(String text, int size) {
    if (text.length <= size) return [text];
    final out = <String>[];
    final buf = StringBuffer();
    for (final line in text.split('\n')) {
      if (buf.length + line.length + 1 > size && buf.isNotEmpty) {
        out.add(buf.toString());
        buf.clear();
      }
      buf.writeln(line);
    }
    if (buf.isNotEmpty) out.add(buf.toString());
    return out;
  }

  /// Turn the model's JSON into proposals, validate categories, find
  /// duplicates (exposed for tests).
  StatementImportResult parseResponse(Map<String, dynamic> json, {required String sourceDescription}) {
    final rows = (json['rows'] as List<dynamic>? ?? const []);
    final names = categories.map((c) => c.name).toList();
    final proposals = <ProposedEntry>[];
    for (final raw in rows) {
      final m = raw as Map<String, dynamic>;
      final date = DateTime.tryParse((m['date'] as String?) ?? '') ?? _now;
      var category = (m['category'] as String?) ?? '';
      var confidence = ((m['confidence'] as num?) ?? 0.5).toDouble().clamp(0, 1).toDouble();
      final alternatives = [
        for (final a in (m['alternatives'] as List<dynamic>? ?? const []))
          if (a is String && names.contains(a) && a != category) a,
      ];
      String? question = (m['question'] as String?)?.trim();
      if (question != null && question.isEmpty) question = null;
      String? skip = (m['skip_reason'] as String?)?.trim();
      if (skip != null && skip.isEmpty) skip = null;
      if (!names.contains(category)) {
        // Unknown category: fall back to what the file knows about this description.
        final learned = _suggest.categoryFor((m['description'] as String?) ?? '');
        category = learned ?? _closestName(category, names) ?? (names.isEmpty ? category : names.last);
        confidence = confidence < 0.5 ? confidence : 0.5;
        question ??= 'Kategorie?';
      }
      var amount = ((m['amount'] as num?) ?? 0).toDouble();
      final cat = categories.where((c) => c.name == category).firstOrNull;
      if (cat != null) {
        // Enforce the sign convention of the file.
        if (cat.isIncome && amount > 0) amount = -amount;
        if (!cat.isIncome && amount < 0 && !cat.isTransfer) amount = -amount;
      }
      // Another currency than the budget's: converted after parsing (convertForeign).
      var currency = ((m['currency'] as String?) ?? '').trim().toUpperCase();
      if (!RegExp(r'^[A-Z]{3}$').hasMatch(currency)) currency = homeCurrency;
      final foreign = currency == homeCurrency ? null : amount;
      final entry = BudgetEntry(
        date: DateTime(date.year, date.month, date.day),
        category: category,
        description: ((m['description'] as String?) ?? '').trim(),
        amount: (amount * 100).round() / 100,
        note: ((m['note'] as String?) ?? '').trim(),
      );
      proposals.add(
        ProposedEntry(
          entry: entry,
          confidence: confidence,
          alternatives: alternatives,
          question: question,
          skipReason: skip,
          sourceLine: ((m['source'] as String?) ?? '').trim(),
          foreignAmount: foreign,
          foreignCurrency: foreign == null ? null : currency,
        ),
      );
    }
    markDuplicates(proposals, existing);
    return StatementImportResult(proposals: proposals, sourceDescription: sourceDescription, notes: (json['notes'] as String?) ?? '');
  }

  /// Same amount (±0.01) within [days] of an existing entry → duplicate.
  /// Each existing entry is matched at most once.
  static void markDuplicates(List<ProposedEntry> proposals, List<BudgetEntry> existing, {int days = 5}) {
    final used = <BudgetEntry>{};
    for (final p in proposals) {
      p.duplicateOf = null;
      if (p.skipReason != null) continue;
      // A foreign amount booked by hand at the bank's rate has another
      // amount, but its note names the original ("180 BYN").
      final foreign = p.foreignCurrency == null || p.foreignAmount == null ? null : _foreignPattern(p.foreignAmount!.abs(), p.foreignCurrency!);
      BudgetEntry? best;
      var bestDays = days + 1;
      for (final e in existing) {
        if (used.contains(e)) continue;
        final sameAmount = (e.amount - p.entry.amount).abs() <= 0.011;
        if (!sameAmount && !(foreign != null && foreign.hasMatch(e.note))) continue;
        final d = (e.date.difference(p.entry.date).inDays).abs();
        if (d <= days && d < bestDays) {
          best = e;
          bestDays = d;
        }
      }
      if (best != null) {
        used.add(best);
        p.duplicateOf = best;
      }
    }
  }

  /// "180 BYN", "180,00 BYN", "180.00 BYN", "BYN 180" in a note.
  static RegExp _foreignPattern(double amount, String currency) {
    final whole = amount.truncate();
    final cents = ((amount - whole) * 100).round();
    final number = cents == 0 ? '$whole(?:[.,]00?)?' : '$whole[.,]${cents.toString().padLeft(2, '0')}';
    return RegExp('(?<![\\d.,])(?:$number\\s*$currency|$currency\\s*$number)(?![\\d])', caseSensitive: false);
  }

  static String? _closestName(String wanted, List<String> names) {
    final w = wanted.toLowerCase();
    for (final n in names) {
      if (n.toLowerCase() == w) return n;
    }
    for (final n in names) {
      if (n.toLowerCase().contains(w) || w.contains(n.toLowerCase())) return n;
    }
    return null;
  }
}

/// Review of the rows the model proposed from a statement or screenshot:
/// tick what to import, fix categories and amounts, answer the model's
/// questions. A row in another currency that could not be converted waits
/// for its amount here.
library;

import 'package:flutter/material.dart';

import '../app.dart';
import '../budget/budget_file.dart';
import '../import/document_templates.dart';
import '../import/exchange_rates.dart';
import '../import/statement_import.dart';
import '../import/template_learner.dart';
import '../l10n/app_localizations.dart';
import 'widgets.dart';

class ImportReviewPage extends StatefulWidget {
  const ImportReviewPage({super.key, required this.result});
  final StatementImportResult result;

  @override
  State<ImportReviewPage> createState() => _ImportReviewPageState();
}

class _ImportReviewPageState extends State<ImportReviewPage> {
  late final List<bool> _selected = [for (final p in widget.result.proposals) p.defaultSelected];

  int get _count => _selected.where((s) => s).length;

  Future<void> _apply() async {
    final l = AppLocalizations.of(context);
    final budget = AppScope.of(context).budget;
    final entries = <BudgetEntry>[];
    for (var i = 0; i < _selected.length; i++) {
      final p = widget.result.proposals[i];
      if (_selected[i] && !p.amountMissing) entries.add(p.entry);
    }
    if (entries.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(l.importNothingSelected)));
      return;
    }
    await budget.addEntries(entries);
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(SnackBar(content: Text(l.importDone(entries.length))));
    final learned = _learnable();
    if (learned != null && await _offerTemplate(learned) && mounted) {
      try {
        await budget.saveTemplate(learned);
        messenger.showSnackBar(SnackBar(content: Text(l.templateSaved(learned.name))));
      } catch (e) {
        messenger.showSnackBar(SnackBar(content: Text(l.importFailed(e.toString()))));
      }
    }
    if (mounted) Navigator.of(context).pop();
  }

  /// A template from the single payment document the model read, built from
  /// the row as the owner imported it; null when there is nothing to learn.
  DocumentTemplate? _learnable() {
    final text = widget.result.learnFrom;
    final scope = AppScope.of(context);
    if (text == null || !scope.settings.hasFolder || widget.result.proposals.length != 1 || !_selected.single) return null;
    final p = widget.result.proposals.single;
    if (p.amountMissing || p.isDuplicate) return null;
    final e = p.entry;
    final income = scope.budget.file?.category(e.category)?.isIncome ?? e.amount < 0;
    return TemplateLearner.learn(
      text,
      ConfirmedBooking(
        date: e.date,
        amount: (p.foreignAmount ?? e.amount).abs(),
        currency: p.foreignCurrency ?? currencyCodeFor(scope.settings.currencySymbol),
        payee: e.description,
        expense: !income,
      ),
    );
  }

  Future<bool> _offerTemplate(DocumentTemplate t) async {
    final l = AppLocalizations.of(context);
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l.templateLearnTitle),
        content: Text(l.templateLearnBody(t.name, AppScope.of(context).budget.templatesFolder)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(l.templateLearnSkip)),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(l.templateLearnSave)),
        ],
      ),
    );
    return yes ?? false;
  }

  /// The amount of a row a learned template read was corrected: the
  /// template may be wrong, offer to delete it.
  void _offerTemplateDelete() {
    final id = widget.result.templateId;
    if (id == null || !id.startsWith(TemplateLearner.idPrefix)) return;
    final l = AppLocalizations.of(context);
    final budget = AppScope.of(context).budget;
    final name = budget.templates.where((t) => t.id == id).firstOrNull?.name ?? id;
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(
      SnackBar(
        content: Text(l.templateReadBy(name)),
        duration: const Duration(seconds: 8),
        action: SnackBarAction(
          label: l.templateDelete,
          onPressed: () async {
            try {
              await budget.deleteTemplate(id);
              messenger.showSnackBar(SnackBar(content: Text(l.templateDeleted)));
            } catch (e) {
              messenger.showSnackBar(SnackBar(content: Text(l.importFailed(e.toString()))));
            }
          },
        ),
      ),
    );
  }

  /// Tap on an amount: type it (a booking in another currency without a
  /// rate, or a rate to correct to what the bank charged).
  Future<void> _editAmount(int i) async {
    final l = AppLocalizations.of(context);
    final budget = AppScope.of(context).budget;
    final p = widget.result.proposals[i];
    final controller = TextEditingController(text: p.entry.amount == 0 ? '' : euroShortPlain(p.entry.amount.abs()));
    final foreign = p.foreignCurrency == null || p.foreignAmount == null ? null : '${euroShortPlain(p.foreignAmount!.abs())} ${p.foreignCurrency}';
    final value = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l.amount),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(suffixText: moneySymbol, helperText: foreign),
          onSubmitted: (t) => Navigator.pop(ctx, parseAmount(t)),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(l.cancel)),
          FilledButton(onPressed: () => Navigator.pop(ctx, parseAmount(controller.text)), child: Text(l.save)),
        ],
      ),
    );
    if (value == null || value == 0 || !mounted) return;
    final income = budget.file?.category(p.entry.category)?.isIncome ?? false;
    final signed = income ? -value.abs() : value.abs();
    final rounded = (signed * 100).round() / 100;
    setState(() {
      widget.result.proposals[i] = p.copyWith(entry: p.entry.copyWith(amount: rounded), amountMissing: false);
      _selected[i] = true;
    });
    // Another rate than the official one is no reading error.
    if (p.foreignCurrency == null && rounded != p.entry.amount) _offerTemplateDelete();
  }

  Future<void> _chooseCategory(int i) async {
    final l = AppLocalizations.of(context);
    final budget = AppScope.of(context).budget;
    final p = widget.result.proposals[i];
    final names = budget.categoriesByName.map((c) => c.name).toList();
    final ordered = [p.entry.category, ...p.alternatives, ...names.where((n) => n != p.entry.category && !p.alternatives.contains(n))];
    final navBar = MediaQuery.of(context).viewPadding.bottom;
    final picked = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      builder: (ctx) => ListView(
        shrinkWrap: true,
        padding: EdgeInsets.only(bottom: navBar),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Text(p.question ?? l.chooseCategory, style: Theme.of(ctx).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text('${p.entry.description} · ${euro(p.entry.amount)}', style: TextStyle(color: Theme.of(ctx).colorScheme.onSurfaceVariant)),
          ),
          const SizedBox(height: 8),
          for (final n in ordered)
            ListTile(
              leading: CategoryDot(name: n),
              title: Text(n),
              trailing: n == p.entry.category
                  ? const Icon(Icons.check)
                  : p.alternatives.contains(n)
                  ? Icon(Icons.auto_awesome, size: 16, color: Theme.of(ctx).colorScheme.primary)
                  : null,
              onTap: () => Navigator.pop(ctx, n),
            ),
        ],
      ),
    );
    if (picked == null) return;
    final cat = budget.file?.category(picked);
    var amount = p.entry.amount;
    if (cat != null) {
      if (cat.isIncome && amount > 0) amount = -amount;
      if (cat.isExpense && amount < 0) amount = -amount;
    }
    setState(() {
      p.entry = p.entry.copyWith(category: picked, amount: amount);
      _selected[i] = true;
    });
    // Offer to remember the choice in the file's rules sheet.
    final pattern = p.entry.description.trim();
    if (pattern.isEmpty || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(
      SnackBar(
        content: Text('$pattern → $picked'),
        action: SnackBarAction(
          label: l.saveAsRule,
          onPressed: () async {
            try {
              await budget.addRule(BudgetRule(pattern: pattern, category: picked));
              messenger.showSnackBar(SnackBar(content: Text(l.ruleSaved(pattern, picked))));
            } catch (e) {
              messenger.showSnackBar(SnackBar(content: Text(l.importFailed(e.toString()))));
            }
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    final proposals = widget.result.proposals;
    return Scaffold(
      appBar: AppBar(
        title: Text(l.importTitle),
        actions: [
          TextButton(
            onPressed: () => setState(() {
              final all = _count < proposals.length;
              for (var i = 0; i < _selected.length; i++) {
                _selected[i] = all && proposals[i].skipReason == null && !proposals[i].amountMissing;
              }
            }),
            child: Text(l.importSelectAll),
          ),
        ],
      ),
      body: proposals.isEmpty
          ? EmptyHint(icon: Icons.inbox_outlined, text: l.importNoText)
          : ListView.builder(
              padding: const EdgeInsets.only(bottom: 96),
              itemCount: proposals.length + 1,
              itemBuilder: (context, i) {
                if (i == 0) {
                  return Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                    child: Text(l.importFromSource(widget.result.sourceDescription), style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
                  );
                }
                final idx = i - 1;
                final p = proposals[idx];
                final e = p.entry;
                final muted = p.isDuplicate || p.skipReason != null;
                final String? flag = p.isDuplicate
                    ? l.importDuplicate
                    : p.skipReason != null
                    ? l.importSkipped(p.skipReason!)
                    : p.needsReview
                    ? (p.question ?? l.importNeedsReview)
                    : null;
                return CheckboxListTile(
                  value: _selected[idx],
                  // A row without an amount asks for it first.
                  onChanged: (v) => v == true && p.amountMissing ? _editAmount(idx) : setState(() => _selected[idx] = v ?? false),
                  controlAffinity: ListTileControlAffinity.leading,
                  dense: true,
                  title: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${dateDm(e.date)} ${e.description.isEmpty ? e.category : e.description}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontWeight: FontWeight.w500, color: muted ? scheme.onSurfaceVariant : null),
                        ),
                      ),
                      InkWell(
                        key: ValueKey('import-amount-$idx'),
                        onTap: () => _editAmount(idx),
                        child: p.amountMissing
                            ? Text(
                                l.amountRequired,
                                style: TextStyle(fontWeight: FontWeight.w600, color: scheme.primary),
                              )
                            : Text(
                                euro(e.amount),
                                style: TextStyle(fontWeight: FontWeight.w600, color: e.amount < 0 ? scheme.tertiary : (muted ? scheme.onSurfaceVariant : scheme.onSurface)),
                              ),
                      ),
                    ],
                  ),
                  subtitle: Row(
                    children: [
                      InkWell(
                        onTap: () => _chooseCategory(idx),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            CategoryDot(name: e.category, size: 8),
                            const SizedBox(width: 6),
                            Text(
                              e.category,
                              style: TextStyle(fontSize: 12, color: p.needsReview && !muted ? scheme.primary : scheme.onSurfaceVariant, fontWeight: p.needsReview ? FontWeight.w600 : null),
                            ),
                            Icon(Icons.arrow_drop_down, size: 16, color: scheme.onSurfaceVariant),
                          ],
                        ),
                      ),
                      if (flag != null) ...[
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            flag,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 12, color: p.isDuplicate || p.skipReason != null ? scheme.onSurfaceVariant : scheme.primary),
                          ),
                        ),
                      ] else if (e.note.isNotEmpty)
                        Expanded(
                          child: Text(
                            ' · ${oneLine(e.note)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                          ),
                        ),
                    ],
                  ),
                );
              },
            ),
      floatingActionButton: proposals.isEmpty ? null : FloatingActionButton.extended(onPressed: _apply, icon: const Icon(Icons.download_done), label: Text(l.importApply(_count))),
    );
  }
}

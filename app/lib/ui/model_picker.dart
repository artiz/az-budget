/// Choosing the OpenAI model: the picker in Settings, and the proposal when
/// OpenAI rejects the configured model during an import.
library;

import 'package:flutter/material.dart';

import '../import/openai_client.dart';
import '../import/openai_models.dart';
import '../l10n/app_localizations.dart';
import 'widgets.dart';

String? _hint(AppLocalizations l, String model) => switch (model) {
      recommendedOpenAiModel => l.openAiModelRecommended,
      cheapestOpenAiModel => l.openAiModelCheapest,
      _ => null,
    };

Widget _modelTile(BuildContext context, String model, {required bool selected}) {
  final hint = _hint(AppLocalizations.of(context), model);
  return ListTile(
    title: Text(model),
    subtitle: hint == null ? null : Text(hint),
    trailing: selected ? const Icon(Icons.check) : null,
    onTap: () => Navigator.pop(context, model),
  );
}

/// The Settings picker: the proposed models, the current one if it is not
/// among them, and a free entry. Returns the chosen id, or null.
Future<String?> pickOpenAiModel(BuildContext context, {required String current}) async {
  final l = AppLocalizations.of(context);
  final models = [...proposedOpenAiModels, if (!proposedOpenAiModels.contains(current)) current];
  const other = '\u0000other';
  final picked = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: DialogTitle(child: Text(l.openAiModel)),
      contentPadding: const EdgeInsets.only(top: 12, bottom: 8),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final m in models) _modelTile(ctx, m, selected: m == current),
            ListTile(title: Text(l.openAiModelOther), leading: const Icon(Icons.edit_outlined), onTap: () => Navigator.pop(ctx, other)),
          ],
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: Text(l.cancel))],
    ),
  );
  if (picked != other || !context.mounted) return picked;
  final controller = TextEditingController(text: proposedOpenAiModels.contains(current) ? '' : current);
  final typed = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: DialogTitle(child: Text(l.openAiModelOther)),
      content: TextField(
        controller: controller,
        autofocus: true,
        autocorrect: false,
        enableSuggestions: false,
        decoration: InputDecoration(hintText: l.openAiModelOtherHint),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: Text(l.cancel)),
        FilledButton(onPressed: () => Navigator.pop(ctx, controller.text.trim()), child: Text(l.save)),
      ],
    ),
  );
  return (typed == null || typed.isEmpty) ? null : typed;
}

/// OpenAI rejected [model]: propose the replacements this key can use
/// ([replacementsFor] on `GET /v1/models`). Returns the chosen id, or null
/// when the user cancels or nothing fits.
Future<String?> proposeReplacementModel(BuildContext context, {required String model, required String apiKey}) {
  return showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _ReplacementDialog(model: model, apiKey: apiKey),
  );
}

class _ReplacementDialog extends StatefulWidget {
  const _ReplacementDialog({required this.model, required this.apiKey});
  final String model;
  final String apiKey;

  @override
  State<_ReplacementDialog> createState() => _ReplacementDialogState();
}

class _ReplacementDialogState extends State<_ReplacementDialog> {
  late final Future<List<String>> _choices = _load();

  Future<List<String>> _load() async {
    List<String>? available;
    try {
      available = await OpenAiClient(apiKey: widget.apiKey, model: widget.model).listModels();
    } on OpenAiException {
      // No list (offline, a key without the models scope): propose the
      // known names; a wrong one is rejected the same way and asked again.
      available = null;
    }
    return replacementsFor(widget.model, available: available);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return AlertDialog(
      title: DialogTitle(child: Text(l.modelUnavailableTitle)),
      content: FutureBuilder<List<String>>(
        future: _choices,
        builder: (context, snap) {
          if (!snap.hasData) {
            return Row(children: [const CircularProgressIndicator(), const SizedBox(width: 20), Expanded(child: Text(l.modelUnavailableChecking))]);
          }
          final choices = snap.data!;
          return SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(choices.isEmpty ? l.modelUnavailableNone : l.modelUnavailableBody(widget.model)),
                const SizedBox(height: 8),
                for (final m in choices) _modelTile(context, m, selected: false),
              ],
            ),
          );
        },
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(l.cancel))],
    );
  }
}

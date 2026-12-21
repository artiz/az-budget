/// The OpenAI models the app proposes, and what to use when OpenAI no longer
/// offers the configured one.
///
/// OpenAI shut gpt-5-mini down in its API on 2026-12-11. Model names change
/// faster than app releases, so a replacement is checked against the models
/// the user's key can actually use (`GET /v1/models`, see
/// [OpenAiClient.listModels]) before the app proposes it, and a family
/// ("terra", "luna") is matched by name when the exact version is not there.
library;

/// The default: the successor OpenAI names for gpt-5-mini.
const String recommendedOpenAiModel = 'gpt-6.1-terra';

/// The cheapest current model; fine for naming categories, weaker on long
/// free-text statements.
const String cheapestOpenAiModel = 'gpt-6-luna';

/// The models Settings offers, best first.
const List<String> proposedOpenAiModels = [recommendedOpenAiModel, cheapestOpenAiModel];

/// Models known to be shut down in OpenAI's API, and what replaces each.
const Map<String, String> retiredOpenAiModels = {
  'gpt-5-mini': recommendedOpenAiModel,
};

/// Same-tier successors tried first when a model turns out to be unavailable,
/// whether or not it is in [retiredOpenAiModels].
const Map<String, String> _successors = {
  ...retiredOpenAiModels,
  'gpt-5-nano': cheapestOpenAiModel,
};

/// "gpt-5-mini-2025-08-07" → "gpt-5-mini": a dated snapshot retires with its model.
String _base(String model) => model.trim().toLowerCase().replaceFirst(RegExp(r'-\d{4}-\d{2}-\d{2}$'), '');

/// Whether OpenAI is known to have shut [model] down.
bool isRetiredOpenAiModel(String model) => retiredOpenAiModels.containsKey(_base(model));

/// The models to propose instead of [model], best first, at most [max].
///
/// Without [available] (the list could not be loaded) the known successor
/// and the proposed models are returned as they are. With it, only models in
/// the list are returned; a candidate that is missing is replaced by the
/// newest model of its family in the list ("gpt-6.1-terra" missing,
/// "gpt-6-terra" there), so a renamed version still resolves.
List<String> replacementsFor(String model, {Iterable<String>? available, int max = 3}) {
  final current = _base(model);
  final candidates = <String>[?_successors[current], ...proposedOpenAiModels];
  final out = <String>[];
  void add(String? m) {
    if (m != null && _base(m) != current && !out.contains(m)) out.add(m);
  }

  if (available == null) {
    candidates.forEach(add);
  } else {
    final ids = available.toSet();
    for (final c in candidates) {
      add(ids.contains(c) ? c : _newestOfFamily(c, ids));
    }
  }
  return out.take(max).toList();
}

/// The newest `gpt-<version>-<family>` in [ids] (no dated snapshots), for
/// [model] = "gpt-6.1-terra" the newest "gpt-…-terra".
String? _newestOfFamily(String model, Set<String> ids) {
  final family = RegExp(r'^gpt-[\d.]+-([a-z]+)$').firstMatch(model)?.group(1);
  if (family == null) return null;
  final pattern = RegExp('^gpt-([\\d.]+)-$family\$');
  String? best;
  List<int>? bestVersion;
  for (final id in ids) {
    final m = pattern.firstMatch(id);
    if (m == null) continue;
    final v = m.group(1)!.split('.').map((p) => int.tryParse(p) ?? 0).toList();
    if (bestVersion == null || _compareVersions(v, bestVersion) > 0) {
      best = id;
      bestVersion = v;
    }
  }
  return best;
}

int _compareVersions(List<int> a, List<int> b) {
  for (var i = 0; i < a.length || i < b.length; i++) {
    final x = i < a.length ? a[i] : 0;
    final y = i < b.length ? b[i] : 0;
    if (x != y) return x.compareTo(y);
  }
  return 0;
}

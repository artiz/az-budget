/// Templates for single payment documents (one booking per file): a
/// banking app's transaction printout, a payment check. A template says how
/// to recognise the document and where its fields are, as plain data, so a
/// known format is read on the device without the model.
///
/// Fields are found by their printed label ("Buchungsdatum", "Сумма"): the
/// value is the rest of that line, or the next line when the label stands
/// alone. That reads both a text layer ("Сумма  180.00 BYN") and OCR, which
/// puts a label and its value on one row or on two.
///
/// Built-in templates ship with the app ([builtInTemplates]); more, or edited
/// ones, are JSON files in the budget folder's `Vorlagen/` (see
/// BudgetService.loadTemplates). A template is data only: strings to look
/// for, never code.
library;

import 'dart:convert';

/// How a field is found.
class TemplateField {
  const TemplateField({this.labels = const [], this.firstLine = false});

  /// Printed labels in front of the value, tried in order.
  final List<String> labels;

  /// The document's first line after the [DocumentTemplate.skipLines]
  /// (a title such as the payee).
  final bool firstLine;

  bool get isEmpty => labels.isEmpty && !firstLine;

  factory TemplateField.fromJson(Object? json) {
    if (json is! Map) return const TemplateField();
    return TemplateField(
      labels: [
        for (final l in (json['labels'] as List? ?? const []))
          if (l is String && l.trim().isNotEmpty) l.trim(),
      ],
      firstLine: json['firstLine'] == true,
    );
  }

  Map<String, Object?> toJson() => {if (labels.isNotEmpty) 'labels': labels, if (firstLine) 'firstLine': true};
}

/// What a template reads from a document.
class TemplateBooking {
  const TemplateBooking({required this.templateId, required this.date, required this.amount, required this.currency, required this.payee, this.purpose = ''});
  final String templateId;
  final DateTime date;

  /// As the bank means it: an outgoing payment negative, money received
  /// positive.
  final double amount;

  /// ISO code, or null when the document shows none (the budget's).
  final String? currency;
  final String payee;
  final String purpose;
}

class DocumentTemplate {
  const DocumentTemplate({
    required this.id,
    required this.name,
    this.version = 1,
    required this.match,
    required this.date,
    required this.amount,
    required this.payee,
    this.purpose = const TemplateField(),
    this.alwaysExpense = false,
    this.skipLines = const [],
  });

  /// File name in `Vorlagen/` and key for overriding a built-in one.
  final String id;
  final String name;

  /// A folder copy replaces the built-in template of the same id when its
  /// version is at least as high.
  final int version;

  /// Every one of these must occur in the text (case and spacing ignored).
  final List<String> match;
  final TemplateField date;

  /// Without labels: the first amount with a currency in the document.
  final TemplateField amount;
  final TemplateField payee;
  final TemplateField purpose;

  /// A payment check shows the amount without a sign: always an expense.
  final bool alwaysExpense;

  /// Lines before the first line ([TemplateField.firstLine]) that are not
  /// part of the document's content: a bank's logo read by OCR.
  final List<String> skipLines;

  static String _norm(String s) => s.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();

  bool matches(String text) {
    if (match.isEmpty) return false;
    final t = _norm(text);
    return match.every((m) => t.contains(_norm(m)));
  }

  static List<String> _lines(String text) => [
    for (final l in text.split('\n'))
      if (l.trim().isNotEmpty) l.trim(),
  ];

  /// The value of the first line that starts with one of [labels]: the rest
  /// of that line, else the next line. Failing that, a line that ends with
  /// the label after its value (OCR that read a row right to left).
  static String? _labelled(List<String> lines, List<String> labels) {
    for (final label in labels) {
      final words = _labelPattern(label);
      final start = RegExp('^\\s*$words(?![\\p{L}\\p{N}])', caseSensitive: false, unicode: true);
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i];
        final m = start.firstMatch(line);
        if (m == null) continue;
        // A separator after the label (": ", " - "), not the minus of "-850,00".
        final rest = line.substring(m.end).replaceFirst(RegExp(r'^(?:[\s:：]|[-–](?!\s*\d))+'), '').trim();
        if (rest.isNotEmpty) return rest;
        if (i + 1 < lines.length) return lines[i + 1];
      }
      final end = RegExp('(?<=\\s)$words\\s*[:：]?\\s*\$', caseSensitive: false, unicode: true);
      for (final line in lines) {
        final m = end.firstMatch(line);
        if (m == null) continue;
        final before = line.substring(0, m.start).trim();
        if (before.isNotEmpty) return before;
      }
    }
    return null;
  }

  /// [label] as a pattern that allows other spacing between its words.
  static String _labelPattern(String label) => label.trim().split(RegExp(r'\s+')).map(RegExp.escape).join(r'\s+');

  String? _firstLine(List<String> lines) {
    for (final line in lines) {
      final n = _norm(line);
      if (skipLines.any((s) => n.startsWith(_norm(s)))) continue;
      return line;
    }
    return null;
  }

  String? _value(List<String> lines, TemplateField f) => f.labels.isNotEmpty ? _labelled(lines, f.labels) : (f.firstLine ? _firstLine(lines) : null);

  static final _dateRe = RegExp(r'(\d{1,2})[./](\d{1,2})[./](\d{4})|(\d{4})-(\d{2})-(\d{2})');

  static DateTime? parseDate(String s) {
    final m = _dateRe.firstMatch(s);
    if (m == null) return null;
    final y = int.parse(m.group(3) ?? m.group(4)!);
    final mo = int.parse(m.group(2) ?? m.group(5)!);
    final d = int.parse(m.group(1) ?? m.group(6)!);
    if (mo < 1 || mo > 12 || d < 1 || d > 31) return null;
    return DateTime(y, mo, d);
  }

  /// "-57,50 EUR", "180.00 BYN", "− 1.234,56 €", "1 234.56 USD".
  static final _amountRe = RegExp(r'([-+−–]?)\s*(\d{1,3}(?:[ .  ]\d{3})+(?:[.,]\d{1,2})?|\d+(?:[.,]\d{1,2})?)\s*([A-Z]{3}|€)?(?![\w])');

  /// (signed amount, currency) from [s]; with [needCurrency] only an amount
  /// followed by a currency counts (no labels: dates and references are
  /// numbers too).
  static (double, String?)? parseAmount(String s, {bool needCurrency = false}) {
    final a = _firstAmount(s, needCurrency: needCurrency);
    return a == null ? null : (a.$1, a.$2);
  }

  /// Whether the amount [parseAmount] finds in [s] is printed with a sign
  /// ("-79,00", "+2.345,67"), not bare as on a payment check.
  static bool amountShowsSign(String s, {bool needCurrency = false}) => _firstAmount(s, needCurrency: needCurrency)?.$3 ?? false;

  static (double, String?, bool)? _firstAmount(String s, {required bool needCurrency}) {
    for (final m in _amountRe.allMatches(s)) {
      final cur = m.group(3);
      if (needCurrency && cur == null) continue;
      var digits = m.group(2)!.replaceAll(RegExp(r'[   ]'), '');
      // The last separator followed by one or two digits is the decimal one.
      final dec = RegExp(r'[.,](\d{1,2})$').firstMatch(digits);
      if (dec != null) {
        digits = '${digits.substring(0, dec.start).replaceAll(RegExp(r'[.,]'), '')}.${dec.group(1)}';
      } else {
        digits = digits.replaceAll(RegExp(r'[.,]'), '');
      }
      final v = double.tryParse(digits);
      if (v == null) continue;
      final negative = m.group(1)!.isNotEmpty && m.group(1) != '+';
      return (negative ? -v : v, cur == '€' ? 'EUR' : cur, m.group(1)!.isNotEmpty);
    }
    return null;
  }

  /// The booking in [text], or null when a field is missing (the document
  /// is not of this kind after all, or OCR lost a field).
  TemplateBooking? read(String text) {
    if (!matches(text)) return null;
    final lines = _lines(text);
    final dateText = _value(lines, date);
    final day = dateText == null ? null : parseDate(dateText);
    if (day == null) return null;
    final (double, String?)? money;
    if (amount.isEmpty) {
      money = parseAmount(lines.join('\n'), needCurrency: true);
    } else {
      final v = _value(lines, amount);
      money = v == null ? null : parseAmount(v);
    }
    if (money == null || money.$1 == 0) return null;
    final who = _value(lines, payee)?.trim() ?? '';
    if (who.isEmpty) return null;
    var value = money.$1;
    if (alwaysExpense) value = -value.abs();
    return TemplateBooking(templateId: id, date: day, amount: value, currency: money.$2, payee: who, purpose: (_value(lines, purpose) ?? '').trim());
  }

  factory DocumentTemplate.fromJson(Map<String, Object?> json) {
    final id = (json['id'] as String?)?.trim() ?? '';
    final match = [
      for (final m in (json['match'] as List? ?? const []))
        if (m is String && m.trim().isNotEmpty) m.trim(),
    ];
    if (id.isEmpty || match.isEmpty) throw const FormatException('a template needs an id and match strings');
    final date = TemplateField.fromJson(json['date']);
    final payee = TemplateField.fromJson(json['payee']);
    if (date.isEmpty || payee.isEmpty) throw const FormatException('a template needs date and payee');
    return DocumentTemplate(
      id: id,
      name: (json['name'] as String?) ?? id,
      version: (json['version'] as num?)?.toInt() ?? 1,
      match: match,
      date: date,
      amount: TemplateField.fromJson(json['amount']),
      payee: payee,
      purpose: TemplateField.fromJson(json['purpose']),
      alwaysExpense: json['alwaysExpense'] == true,
      skipLines: [
        for (final s in (json['skipLines'] as List? ?? const []))
          if (s is String) s,
      ],
    );
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'version': version,
    'match': match,
    'date': date.toJson(),
    'amount': amount.toJson(),
    'payee': payee.toJson(),
    if (!purpose.isEmpty) 'purpose': purpose.toJson(),
    if (alwaysExpense) 'alwaysExpense': true,
    if (skipLines.isNotEmpty) 'skipLines': skipLines,
  };

  String toPrettyJson() => const JsonEncoder.withIndent('  ').convert(toJson());

  /// The first template that reads [text].
  static TemplateBooking? readAny(Iterable<DocumentTemplate> templates, String text) {
    for (final t in templates) {
      final b = t.read(text);
      if (b != null) return b;
    }
    return null;
  }

  /// [builtIn] with the folder's templates on top: a folder template with
  /// the same id wins when its version is at least the built-in one's.
  static List<DocumentTemplate> merge(List<DocumentTemplate> builtIn, List<DocumentTemplate> folder) {
    final byId = {for (final t in builtIn) t.id: t};
    for (final t in folder) {
      final b = byId[t.id];
      if (b == null || t.version >= b.version) byId[t.id] = t;
    }
    // Folder-only templates first: the more specific ones a user added.
    return [...byId.values.where((t) => !builtIn.any((b) => b.id == t.id)), ...byId.values.where((t) => builtIn.any((b) => b.id == t.id))];
  }
}

/// Formats the app reads without the model.
const List<DocumentTemplate> builtInTemplates = [
  // George (Erste Bank / Sparkasse): "Transaktion…" PDF, a picture read by OCR.
  DocumentTemplate(
    id: 'erste-george-transaktion',
    name: 'Erste Bank / Sparkasse – George Transaktion',
    match: ['Diese Transaktion wurde gebucht', 'Buchungsdatum'],
    date: TemplateField(labels: ['Buchungsdatum', 'Valuta']),
    amount: TemplateField(),
    payee: TemplateField(labels: ['Partner', 'Sendername']),
    purpose: TemplateField(labels: ['Buchungsinfo', 'Zahlungsreferenz', 'Verwendungszweck']),
  ),
  // ERIP payment check of a Belarusian bank app (Priorbank "карт-чек").
  DocumentTemplate(
    id: 'erip-kart-chek',
    name: 'ЕРИП: карт-чек (Приорбанк и др.)',
    match: ['карт-чек', 'Сумма'],
    date: TemplateField(labels: ['Дата']),
    amount: TemplateField(labels: ['Сумма']),
    payee: TemplateField(labels: ['Услуга', 'Получатель платежа']),
    purpose: TemplateField(labels: ['№ телефона/№ договора/№ счета', 'Лицевой счет']),
    alwaysExpense: true,
  ),
];

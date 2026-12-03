/// Learning a [DocumentTemplate] from one document the model read and the
/// owner confirmed: where its date, amount and payee are printed, by label.
///
/// Built from the confirmed values, not from the model's answer as such, and
/// only kept when the new template reads the same document back to exactly
/// those values. On the device, without the model: the text never leaves it
/// for this. A learned template is an ordinary JSON file in `Vorlagen/`
/// (id `learned-…`), to be edited or deleted like any other.
library;

import 'document_templates.dart';

/// What the owner confirmed for the document.
class ConfirmedBooking {
  const ConfirmedBooking({required this.date, required this.amount, required this.currency, required this.payee, required this.expense});
  final DateTime date;

  /// As the document shows it, without sign (a foreign amount before
  /// conversion).
  final double amount;

  /// ISO code of [amount].
  final String currency;

  /// The description as booked.
  final String payee;
  final bool expense;
}

/// A printed label and its value; [sameLine] when both stand on one line.
typedef _Pair = ({String label, String value, bool sameLine});

class TemplateLearner {
  TemplateLearner._();

  static const String idPrefix = 'learned-';

  /// Longer texts are statements or letters, not one payment printout.
  static const int maxChars = 4000;

  static bool isLearned(DocumentTemplate t) => t.id.startsWith(idPrefix);

  static String _norm(String s) => s.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();
  static final _digit = RegExp(r'\d');
  static final _letter = RegExp(r'\p{L}', unicode: true);

  /// Labels of a printed date that is not the booking's.
  static final _notBookingDate = RegExp(r'druck|print|erstellt|abgerufen|сформир|печат|выдан', caseSensitive: false);
  static final _dateLabel = RegExp(r'dat|valuta|buch|book|дата|date', caseSensitive: false);
  static final _purposeLabel = RegExp(r'zweck|buchungsinfo|referenz|reference|purpose|назначени|лицев|договор|счет', caseSensitive: false);

  static int _words(String s) => s.split(RegExp(r'\s+')).where(_letter.hasMatch).length;

  /// A label is a short name ("Buchungsdatum", "Valuta (Wertstellung)",
  /// "№ телефона/№ договора"), never a sentence or a number.
  static bool _isLabel(String s) => s.isNotEmpty && s.length <= 32 && !_digit.hasMatch(s) && _words(s) <= 3;

  /// The boxes of an OCR row (joined by two spaces), or a text-layer line.
  static List<String> _segments(String line) => line.split(RegExp(r'\s{2,}')).map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
  static String _cleanLabel(String s) => s.trim().replaceFirst(RegExp(r'[:：]$'), '').trim();

  /// Label/value pairs, those on one line first ("Label  value", "Label:
  /// value"), then a label alone on its line with the value on the next one
  /// (OCR of a column layout). One line is the stronger sign: a name above
  /// an address is no label.
  static List<_Pair> _pairs(List<String> lines) {
    final same = <_Pair>[];
    final next = <_Pair>[];
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      final segs = _segments(line);
      final colon = RegExp(r'^([^:：]{1,32})[:：]\s*(.+)$').firstMatch(line);
      if (segs.length >= 2 && _isLabel(_cleanLabel(segs.first))) {
        same.add((label: _cleanLabel(segs.first), value: segs.skip(1).join('  '), sameLine: true));
      } else if (colon != null && _isLabel(colon.group(1)!.trim())) {
        same.add((label: colon.group(1)!.trim(), value: colon.group(2)!.trim(), sameLine: true));
      } else if (segs.length == 1 && _isLabel(_cleanLabel(line)) && i + 1 < lines.length && _segments(lines[i + 1]).length == 1) {
        next.add((label: _cleanLabel(line), value: lines[i + 1], sameLine: false));
      }
    }
    return [...same, ...next];
  }

  /// A template for [text] that reads [confirmed] back, or null when the
  /// document does not show the values (the owner booked something else, or
  /// the model rewrote the payee) or the format cannot be told apart.
  static DocumentTemplate? learn(String text, ConfirmedBooking confirmed) {
    if (text.length > maxChars || confirmed.amount == 0) return null;
    final lines = [
      for (final l in text.split('\n'))
        if (l.trim().isNotEmpty) l.trim(),
    ];
    final whole = lines.join('\n');
    final pairs = _pairs(lines);
    final cents = (confirmed.amount.abs() * 100).round();
    bool sameAmount((double, String?)? m) => m != null && (m.$1.abs() * 100).round() == cents;

    // Date: labels whose value is the booking day, date labels first.
    final dateLabels = <String>{
      for (final p in pairs)
        if (DocumentTemplate.parseDate(p.value) == confirmed.date && !_notBookingDate.hasMatch(p.label)) p.label,
    }.toList();
    dateLabels.sort((a, b) => (_dateLabel.hasMatch(a) ? 0 : 1).compareTo(_dateLabel.hasMatch(b) ? 0 : 1));
    if (dateLabels.isEmpty) return null;
    final date = TemplateField(labels: dateLabels.take(2).toList());

    // Amount: a label on its line, else the first amount with a currency in
    // the document (a headline "-79,00 EUR"), else a label above it.
    _Pair? amountPair(bool sameLine) => pairs.where((p) => p.sameLine == sameLine && !date.labels.contains(p.label) && sameAmount(DocumentTemplate.parseAmount(p.value))).firstOrNull;
    final TemplateField amount;
    final String amountSource;
    final labelled = amountPair(true);
    final above = amountPair(false);
    if (labelled != null) {
      amount = TemplateField(labels: [labelled.label]);
      amountSource = labelled.value;
    } else if (sameAmount(DocumentTemplate.parseAmount(whole, needCurrency: true))) {
      amount = const TemplateField();
      amountSource = whole;
    } else if (above != null) {
      amount = TemplateField(labels: [above.label]);
      amountSource = above.value;
    } else {
      return null;
    }
    final signed = DocumentTemplate.amountShowsSign(amountSource, needCurrency: amount.isEmpty);

    // Payee: a label whose value is the description, else one whose value
    // holds it (the shortest), else the line the document starts with.
    final d = _norm(confirmed.payee);
    if (d.isEmpty) return null;
    final used = {...date.labels, ...amount.labels};
    final free = pairs.where((p) => !used.contains(p.label)).toList();
    final holding = free.where((p) => _norm(p.value).contains(d) && p.value.length <= 60).toList()..sort((a, b) => a.value.length.compareTo(b.value.length));
    final payeePair = free.where((p) => _norm(p.value) == d).firstOrNull ?? holding.firstOrNull;
    final TemplateField payee;
    var skipLines = <String>[];
    if (payeePair != null) {
      payee = TemplateField(labels: [payeePair.label]);
    } else {
      final at = lines.indexWhere((l) => _norm(_segments(l).first) == d);
      if (at < 0 || at > 2 || lines.take(at).any(_digit.hasMatch)) return null;
      payee = const TemplateField(firstLine: true);
      skipLines = lines.take(at).toList();
    }

    // Purpose: a label that says so, when there is one.
    final purposeLabel = free.where((p) => p.label != payeePair?.label && p.value != payeePair?.value && _purposeLabel.hasMatch(p.label)).map((p) => p.label).firstOrNull;
    final purpose = purposeLabel == null ? const TemplateField() : TemplateField(labels: [purposeLabel]);

    // Recognised by its labels and a fixed sentence of the printout ("Diese
    // Transaktion wurde gebucht."): a box without digits that is neither a
    // label nor a value of this document.
    final known = {
      for (final p in pairs) ...[_norm(p.label), _norm(p.value)],
      d,
    };
    final phrases = <String>{
      for (final l in lines)
        for (final s in _segments(l))
          if (!_digit.hasMatch(s) && _words(s) >= 2 && s.length >= 10 && s.length <= 60 && !known.contains(_norm(s)) && !known.contains(_norm(_cleanLabel(s)))) s,
    }.toList()..sort((a, b) => b.length.compareTo(a.length));
    final match = <String>{...date.labels.take(1), ...amount.labels, ...payee.labels, ...purpose.labels, ...phrases.take(1)};
    // Too few to tell the format apart: the document's other labels.
    final others = pairs.where((p) => p.sameLine).map((p) => p.label).where((l) => l.length >= 4 && !match.contains(l)).toSet().toList()..sort((a, b) => b.length.compareTo(a.length));
    for (final l in others) {
      if (match.length >= 3) break;
      match.add(l);
    }
    if (match.length < 3) return null;

    final name = phrases.isNotEmpty ? phrases.first : match.join(' / ');
    var template = DocumentTemplate(
      id: '$idPrefix${_slug(name)}-${_hash(match.join('|'))}',
      name: name,
      match: match.toList(),
      date: date,
      amount: amount,
      payee: payee,
      purpose: purpose,
      skipLines: skipLines,
    );
    if (!signed) {
      // A payment check prints the amount without a sign: always an
      // expense. A bare amount of money received says nothing about the
      // next document of the kind, so nothing is learned from it.
      if (!confirmed.expense) return null;
      template = DocumentTemplate.fromJson({...template.toJson(), 'alwaysExpense': true});
    }

    // It must read this document back to what was confirmed.
    final b = template.read(text);
    if (b == null) return null;
    final signOk = confirmed.expense ? b.amount < 0 : b.amount > 0;
    final currencyOk = (b.currency ?? confirmed.currency) == confirmed.currency;
    if (b.date != confirmed.date || (b.amount.abs() * 100).round() != cents || !signOk || !currencyOk || !_norm(b.payee).contains(d)) return null;
    return template;
  }

  static String _slug(String s) {
    final t = s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-').replaceAll(RegExp(r'^-+|-+$'), '');
    if (t.isEmpty) return 'format';
    return t.length > 24 ? t.substring(0, 24).replaceAll(RegExp(r'-+$'), '') : t;
  }

  /// FNV-1a, 6 hex digits: the same format learned twice gets the same id.
  static String _hash(String s) {
    var h = 0x811c9dc5;
    for (final c in s.codeUnits) {
      h ^= c;
      h = (h * 0x01000193) & 0xffffffff;
    }
    return h.toRadixString(16).padLeft(8, '0').substring(0, 6);
  }
}

/// The JPEG images embedded in a PDF, for PDFs without a text layer: a
/// transaction confirmation from a banking app (George "Transaktion…"),
/// a scanned page. Each page of such a file is usually one JPEG, stored
/// as-is (`/Filter /DCTDecode`), so its bytes are a complete JPEG file that
/// the receipt OCR reads like a photo. No rendering, no decoding.
library;

import 'dart:convert';
import 'dart:typed_data';

class PdfImage {
  const PdfImage({required this.bytes, this.width, this.height});
  final Uint8List bytes;
  final int? width;
  final int? height;
}

class PdfImages {
  PdfImages._();

  /// Images smaller than this on either side are logos or icons, not pages.
  static const int minSide = 300;

  /// The JPEG images of [pdf] in file order, logos left out.
  static List<PdfImage> jpegs(Uint8List pdf, {int limit = 8}) {
    // Latin-1 maps every byte to one char, so string offsets are byte offsets.
    final s = latin1.decode(pdf, allowInvalid: true);
    final out = <PdfImage>[];
    final streamRe = RegExp(r'stream\r?\n');
    var from = 0;
    while (out.length < limit) {
      final m = streamRe.firstMatch(s.substring(from));
      if (m == null) break;
      final start = from + m.end;
      final keyword = from + m.start;
      from = start;
      if (keyword >= 3 && s.substring(keyword - 3, keyword) == 'end') continue; // "endstream"
      // The stream's dictionary: from the object header before it.
      final objAt = s.lastIndexOf(' obj', keyword);
      if (objAt < 0) continue;
      final dict = s.substring(objAt, keyword);
      if (!dict.contains('/DCTDecode') || !RegExp(r'/Subtype\s*/Image').hasMatch(dict)) continue;
      final end = s.indexOf('endstream', start);
      if (end < 0) break;
      var data = Uint8List.sublistView(pdf, start, end);
      // A complete JPEG: SOI at the start, up to the last EOI.
      if (data.length < 4 || data[0] != 0xFF || data[1] != 0xD8) continue;
      var eoi = data.length - 2;
      while (eoi > 2 && !(data[eoi] == 0xFF && data[eoi + 1] == 0xD9)) {
        eoi--;
      }
      if (eoi > 2) data = Uint8List.sublistView(data, 0, eoi + 2);
      final w = int.tryParse(RegExp(r'/Width\s+(\d+)').firstMatch(dict)?.group(1) ?? '');
      final h = int.tryParse(RegExp(r'/Height\s+(\d+)').firstMatch(dict)?.group(1) ?? '');
      if ((w != null && w < minSide) || (h != null && h < minSide)) continue;
      out.add(PdfImage(bytes: Uint8List.fromList(data), width: w, height: h));
      from = end;
    }
    return out;
  }
}

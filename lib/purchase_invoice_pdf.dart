import 'package:intl/intl.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

Future<void> printPurchaseInvoice({
  required Map<String, dynamic> invoice,
  required List<Map<String, dynamic>> lines,
}) async {
  final fontData = await rootBundle.load('assets/fonts/Amiri-Regular.ttf');
  final font = pw.Font.ttf(fontData);
  final logoData = await rootBundle.load('assets/icon/app_icon.png');
  final logo = pw.MemoryImage(logoData.buffer.asUint8List());
  final pdf = pw.Document();
  double n(dynamic value) => (value as num?)?.toDouble() ?? 0;
  String money(num value) => '${NumberFormat('#,##0.00', 'en_US').format(value)} ج.م';
  final dateValue = DateTime.tryParse(invoice['invoice_date']?.toString() ?? '');
  final date = dateValue == null ? '-' : DateFormat('dd/MM/yyyy').format(dateValue.toLocal());
  final supplier = invoice['supplier'] as Map<String, dynamic>? ?? {};
  final subtotal = n(invoice['subtotal']) - n(invoice['discount_total']) + n(invoice['tax_total']);
  final total = n(invoice['total']);
  final paid = n(invoice['paid_total']);
  final remaining = (total - paid).clamp(0, double.infinity).toDouble();
  final blue = PdfColor.fromHex('#173B68');
  final orange = PdfColor.fromHex('#E28B35');
  final pale = PdfColor.fromHex('#F2F5F9');
  final dark = PdfColor.fromHex('#4A4A4A');

  pdf.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.a4,
    margin: const pw.EdgeInsets.fromLTRB(30, 28, 30, 30),
    theme: pw.ThemeData.withFont(base: font, bold: font),
    textDirection: pw.TextDirection.rtl,
    build: (context) => [
      pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Image(logo, width: 76, height: 76, fit: pw.BoxFit.contain),
          pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.end,
            children: [
              pw.Text('فاتورة مشتريات', style: pw.TextStyle(font: font, fontSize: 27, color: blue, fontWeight: pw.FontWeight.bold)),
              pw.SizedBox(height: 5),
              pw.Text('رقم الفاتورة: #${invoice['invoice_number'] ?? '-'}', style: pw.TextStyle(font: font, fontSize: 11, color: dark)),
              pw.Text('التاريخ: $date', style: pw.TextStyle(font: font, fontSize: 11, color: dark)),
              if ((invoice['supplier_invoice_number'] ?? '').toString().isNotEmpty)
                pw.Text('رقم فاتورة المورد: ${invoice['supplier_invoice_number']}', style: pw.TextStyle(font: font, fontSize: 10, color: dark)),
            ],
          ),
        ],
      ),
      pw.SizedBox(height: 12),
      pw.Container(height: 3, color: orange),
      pw.SizedBox(height: 16),
      pw.Text('بيانات المورد', style: pw.TextStyle(font: font, fontSize: 15, color: blue, fontWeight: pw.FontWeight.bold)),
      pw.SizedBox(height: 7),
      pw.Text('اسم المورد: ${supplier['name'] ?? 'بدون تحديد مورد'}', style: pw.TextStyle(font: font, fontSize: 11, color: dark)),
      pw.SizedBox(height: 18),
      pw.Table(
        border: pw.TableBorder.all(color: PdfColors.grey400, width: .5),
        columnWidths: {
          0: const pw.FlexColumnWidth(1.15),
          1: const pw.FlexColumnWidth(1.2),
          2: const pw.FlexColumnWidth(.8),
          3: const pw.FlexColumnWidth(3.2),
          4: const pw.FlexColumnWidth(.55),
        },
        children: [
          pw.TableRow(
            decoration: pw.BoxDecoration(color: blue),
            children: ['الإجمالي', 'تكلفة الوحدة', 'الكمية', 'البيان', 'م'].map((label) =>
              pw.Padding(
                padding: const pw.EdgeInsets.all(8),
                child: pw.Text(label, textAlign: pw.TextAlign.center,
                  style: pw.TextStyle(font: font, fontSize: 10, color: PdfColors.white, fontWeight: pw.FontWeight.bold)),
              )).toList(),
          ),
          ...List.generate(lines.length, (index) {
            final line = lines[index];
            final qty = n(line['quantity']);
            final cost = n(line['unit_cost']);
            final lineTotal = n(line['line_total']);
            final name = ((line['products'] as Map?)?['name'] ?? line['description'] ?? 'صنف').toString();
            final values = [money(lineTotal), money(cost), NumberFormat('#,##0.###').format(qty), name, '${index + 1}'];
            return pw.TableRow(
              decoration: pw.BoxDecoration(color: index.isEven ? pale : PdfColors.white),
              children: values.map((value) => pw.Padding(
                padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 9),
                child: pw.Text(value, textAlign: pw.TextAlign.center,
                  style: pw.TextStyle(font: font, fontSize: 9, color: dark)),
              )).toList(),
            );
          }),
        ],
      ),
      pw.SizedBox(height: 18),
      pw.Align(
        alignment: pw.Alignment.centerLeft,
        child: pw.Container(
          width: 260,
          child: pw.Column(children: [
            _purchaseSummaryRow('إجمالي الأصناف', money(subtotal), font, dark),
            _purchaseSummaryRow('المدفوع', money(paid), font, dark),
            pw.SizedBox(height: 5),
            pw.Container(
              color: orange,
              padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 9),
              child: pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Text('إجمالي الفاتورة', style: pw.TextStyle(font: font, fontSize: 12, color: PdfColors.white, fontWeight: pw.FontWeight.bold)),
                  pw.Text(money(total), style: pw.TextStyle(font: font, fontSize: 12, color: PdfColors.white, fontWeight: pw.FontWeight.bold)),
                ],
              ),
            ),
            pw.SizedBox(height: 5),
            _purchaseSummaryRow('المتبقي للمورد', money(remaining), font, blue),
          ]),
        ),
      ),
      if ((invoice['notes'] ?? '').toString().trim().isNotEmpty) ...[
        pw.SizedBox(height: 16),
        pw.Text('ملاحظات: ${invoice['notes']}', style: pw.TextStyle(font: font, fontSize: 10, color: dark)),
      ],
      pw.SizedBox(height: 30),
      pw.Center(child: pw.Text('Roll N Box • سجل مشتريات منظم وواضح', style: pw.TextStyle(font: font, fontSize: 12, color: blue, fontWeight: pw.FontWeight.bold))),
    ],
  ));
  await Printing.layoutPdf(
    onLayout: (_) async => pdf.save(),
    name: 'Roll-N-Box-Purchase-${invoice['invoice_number'] ?? 'invoice'}.pdf',
  );
}

pw.Widget _purchaseSummaryRow(String label, String value, pw.Font font, PdfColor color) => pw.Padding(
  padding: const pw.EdgeInsets.symmetric(vertical: 4),
  child: pw.Row(
    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
    children: [
      pw.Text(label, style: pw.TextStyle(font: font, fontSize: 10, color: color)),
      pw.Text(value, style: pw.TextStyle(font: font, fontSize: 10, color: color)),
    ],
  ),
);

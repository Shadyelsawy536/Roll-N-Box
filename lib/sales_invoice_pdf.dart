import 'dart:typed_data';
import 'package:flutter/services.dart' show rootBundle;
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

Future<void> printSalesInvoice({required Map<String, dynamic> invoice, required List<Map<String, dynamic>> lines}) async {
  final fontData = await rootBundle.load('assets/fonts/Amiri-Regular.ttf');
  final font = pw.Font.ttf(fontData);
  final logoData = await rootBundle.load('assets/icon/app_icon.png');
  final logo = pw.MemoryImage(logoData.buffer.asUint8List());
  final pdf = pw.Document();
  double n(dynamic value) => (value as num?)?.toDouble() ?? 0;
  String money(num value) => '${NumberFormat('#,##0.00', 'en_US').format(value)} ج.م';
  final dateValue = DateTime.tryParse(invoice['invoice_date']?.toString() ?? '');
  final date = dateValue == null ? '-' : DateFormat('dd/MM/yyyy').format(dateValue.toLocal());
  final customer = invoice['customer'] as Map<String, dynamic>? ?? {};
  final subtotal = n(invoice['subtotal']) - n(invoice['discount_total']) + n(invoice['tax_total']);
  final shipping = n(invoice['shipping_amount']), total = n(invoice['total']);
  final blue = PdfColor.fromHex('#173B68'), orange = PdfColor.fromHex('#E28B35'), pale = PdfColor.fromHex('#F2F5F9'), dark = PdfColor.fromHex('#4A4A4A');
  pdf.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.a4, margin: const pw.EdgeInsets.fromLTRB(30, 28, 30, 30),
    theme: pw.ThemeData.withFont(base: font, bold: font), textDirection: pw.TextDirection.rtl,
    build: (context) => [
      pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
        pw.Image(logo, width: 76, height: 76, fit: pw.BoxFit.contain),
        pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
          pw.Text('فاتورة', style: pw.TextStyle(font: font, fontSize: 30, color: blue, fontWeight: pw.FontWeight.bold)),
          pw.SizedBox(height: 5),
          pw.Text('رقم الفاتورة: #${invoice['invoice_number'] ?? '-'}', style: pw.TextStyle(font: font, fontSize: 11, color: dark)),
          pw.Text('التاريخ: $date', style: pw.TextStyle(font: font, fontSize: 11, color: dark)),
        ]),
      ]),
      pw.SizedBox(height: 12), pw.Container(height: 3, color: orange), pw.SizedBox(height: 16),
      pw.Text('بيانات العميل', style: pw.TextStyle(font: font, fontSize: 15, color: blue, fontWeight: pw.FontWeight.bold)),
      pw.SizedBox(height: 7),
      pw.Row(children: [
        pw.Expanded(child: pw.Text('الاسم: ${customer['name'] ?? 'بيع نقدي'}', style: pw.TextStyle(font: font, fontSize: 11))),
        pw.Expanded(child: pw.Text('الهاتف: ${customer['phone'] ?? '-'}', style: pw.TextStyle(font: font, fontSize: 11))),
      ]),
      pw.SizedBox(height: 5), pw.Text('العنوان: ${customer['address'] ?? '-'}', style: pw.TextStyle(font: font, fontSize: 11)),
      pw.SizedBox(height: 18),
      pw.Table(border: pw.TableBorder.all(color: PdfColors.grey400, width: .5),
        columnWidths: {0: const pw.FlexColumnWidth(1.15), 1: const pw.FlexColumnWidth(1.2), 2: const pw.FlexColumnWidth(.8), 3: const pw.FlexColumnWidth(3.2), 4: const pw.FlexColumnWidth(.55)},
        children: [
          pw.TableRow(decoration: pw.BoxDecoration(color: blue), children: ['الإجمالي','سعر الوحدة','الكمية','البيان','م'].map((label) =>
            pw.Padding(padding: const pw.EdgeInsets.all(8), child: pw.Text(label, textAlign: pw.TextAlign.center, style: pw.TextStyle(font: font, fontSize: 10, color: PdfColors.white, fontWeight: pw.FontWeight.bold)))).toList()),
          ...List.generate(lines.length, (index) {
            final line = lines[index], qty = n(line['quantity']), price = n(line['unit_price']), lineTotal = n(line['line_total']);
            final name = ((line['products'] as Map?)?['name'] ?? line['description'] ?? 'صنف').toString();
            final values = [money(lineTotal), money(price), NumberFormat('#,##0.###').format(qty), name, '${index + 1}'];
            return pw.TableRow(decoration: pw.BoxDecoration(color: index.isEven ? pale : PdfColors.white),
              children: values.map((value) => pw.Padding(padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 9),
                child: pw.Text(value, textAlign: pw.TextAlign.center, style: pw.TextStyle(font: font, fontSize: 9, color: dark)))).toList());
          }),
        ]),
      pw.SizedBox(height: 18),
      pw.Align(alignment: pw.Alignment.centerLeft, child: pw.Container(width: 250, child: pw.Column(children: [
        _summaryRow('إجمالي الأصناف', money(subtotal), font, dark), _summaryRow('الشحن', money(shipping), font, dark),
        pw.SizedBox(height: 5),
        pw.Container(color: orange, padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 9),
          child: pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
            pw.Text('الإجمالي النهائي', style: pw.TextStyle(font: font, fontSize: 12, color: PdfColors.white, fontWeight: pw.FontWeight.bold)),
            pw.Text(money(total), style: pw.TextStyle(font: font, fontSize: 12, color: PdfColors.white, fontWeight: pw.FontWeight.bold)),
          ])),
      ]))),
      pw.SizedBox(height: 30),
      pw.Center(child: pw.Text('شكرًا لتعاملكم مع Roll N Box', style: pw.TextStyle(font: font, fontSize: 13, color: blue, fontWeight: pw.FontWeight.bold))),
    ],
  ));
  await Printing.layoutPdf(onLayout: (_) async => pdf.save(), name: 'Roll-N-Box-Invoice-${invoice['invoice_number'] ?? 'invoice'}.pdf');
}

pw.Widget _summaryRow(String label, String value, pw.Font font, PdfColor color) => pw.Padding(
  padding: const pw.EdgeInsets.symmetric(vertical: 4),
  child: pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
    pw.Text(label, style: pw.TextStyle(font: font, fontSize: 10, color: color)),
    pw.Text(value, style: pw.TextStyle(font: font, fontSize: 10, color: color)),
  ]),
);

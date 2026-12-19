import 'package:flutter/material.dart';
import 'money_format.dart';
import 'sales_invoice_pdf.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class SalesPage extends StatefulWidget {
  const SalesPage({super.key});
  @override
  State<SalesPage> createState() => _SalesPageState();
}

class _SalesPageState extends State<SalesPage> {
  final db = Supabase.instance.client;
  final items = <Map<String, dynamic>>[];
  List<Map<String, dynamic>> products = [], customers = [], warehouses = [], cashboxes = [], invoices = [];
  String? warehouseId, customerId, cashboxId;
  String paymentMethod = 'cash';
  final paid = TextEditingController(text: '0');
  final shipping = TextEditingController(text: '0');
  final notes = TextEditingController();
  bool loading = true, saving = false;
  String? error;

  @override
  void initState() { super.initState(); load(); }
  @override
  void dispose() { paid.dispose(); shipping.dispose(); notes.dispose(); super.dispose(); }

  Future<void> load() async {
    setState(() { loading = true; error = null; });
    try {
      final r = await Future.wait([
        db.from('products').select('id,name,sale_price,cost_price,track_stock').eq('is_active', true).order('name'),
        db.from('customers').select('id,name').eq('is_active', true).order('name'),
        db.from('warehouses').select('id,name,is_default').eq('is_active', true).order('name'),
        db.from('cashboxes').select('id,name,is_default').eq('is_active', true).order('name'),
        db.from('sales_invoices').select('id,invoice_number,invoice_date,due_date,notes,customer_id,warehouse_id,subtotal,discount_total,tax_total,total,shipping_amount,paid_total,payment_status,customers(name,phone,address),warehouses(name)').eq('status', 'posted').order('created_at', ascending: false).limit(30),
      ]);
      if (!mounted) return;
      setState(() {
        products = List<Map<String,dynamic>>.from(r[0]);
        customers = List<Map<String,dynamic>>.from(r[1]);
        warehouses = List<Map<String,dynamic>>.from(r[2]);
        cashboxes = List<Map<String,dynamic>>.from(r[3]);
        invoices = List<Map<String,dynamic>>.from(r[4]);
        warehouseId ??= warehouses.where((x) => x['is_default'] == true).map((x) => x['id'].toString()).firstOrNull ?? (warehouses.isEmpty ? null : warehouses.first['id'].toString());
        cashboxId ??= cashboxes.where((x) => x['is_default'] == true).map((x) => x['id'].toString()).firstOrNull ?? (cashboxes.isEmpty ? null : cashboxes.first['id'].toString());
      });
    } catch (e) { if (mounted) setState(() => error = 'تعذر تحميل بيانات المبيعات: $e'); }
    finally { if (mounted) setState(() => loading = false); }
  }

  double get shippingAmount => double.tryParse(shipping.text.trim()) ?? 0;
  double get itemsTotal => items.fold(0, (s, i) => s + (i['quantity'] as double) * (i['unit_price'] as double) - (i['discount_amount'] as double) + (i['tax_amount'] as double));
  double get total => itemsTotal + shippingAmount;
  double get paidAmount => double.tryParse(paid.text.trim()) ?? 0;
  String money(num value) => '${formatMoney(value)} ج.م';

  Future<void> addItem() async {
    if (products.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('أضف صنفًا أولًا من شاشة الأصناف')));
      return;
    }
    String? productId = products.first['id'].toString();
    final qty = TextEditingController(text: '1');
    final price = TextEditingController(text: products.first['sale_price']?.toString() ?? '0');
    final form = GlobalKey<FormState>();
    final result = await showDialog<Map<String,dynamic>>(context: context, builder: (ctx) => StatefulBuilder(builder: (ctx, setDialog) => Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        title: const Text('إضافة صنف للفاتورة'),
        content: SizedBox(width: 420, child: Form(key: form, child: Column(mainAxisSize: MainAxisSize.min, children: [
          DropdownButtonFormField<String>(
            value: productId, isExpanded: true, decoration: const InputDecoration(labelText: 'الصنف'),
            items: products.map((p) => DropdownMenuItem(value: p['id'].toString(), child: Text(p['name'].toString(), overflow: TextOverflow.ellipsis))).toList(),
            onChanged: (v) { setDialog(() { productId = v; price.text = products.firstWhere((p) => p['id'].toString() == v)['sale_price']?.toString() ?? '0'; }); },
          ),
          const SizedBox(height: 10),
          TextFormField(controller: qty, decoration: const InputDecoration(labelText: 'الكمية'), keyboardType: const TextInputType.numberWithOptions(decimal: true), validator: (v) { final n = double.tryParse(v ?? ''); return n != null && n > 0 ? null : 'أدخل كمية أكبر من صفر'; }),
          const SizedBox(height: 10),
          TextFormField(controller: price, decoration: const InputDecoration(labelText: 'سعر بيع الوحدة'), keyboardType: const TextInputType.numberWithOptions(decimal: true), validator: (v) { final n = double.tryParse(v ?? ''); return n != null && n >= 0 ? null : 'السعر غير صحيح'; }),
        ]))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
          FilledButton(onPressed: () {
            if (!form.currentState!.validate() || productId == null) return;
            final p = products.firstWhere((p) => p['id'].toString() == productId);
            Navigator.pop(ctx, {'product_id': productId, 'name': p['name'].toString(), 'quantity': double.parse(qty.text), 'unit_price': double.parse(price.text), 'discount_amount': 0.0, 'tax_amount': 0.0});
          }, child: const Text('إضافة')),
        ],
      ),
    )));
    qty.dispose(); price.dispose();
    if (result != null && mounted) setState(() {
      final idx = items.indexWhere((i) => i['product_id'] == result['product_id']);
      if (idx >= 0) {
        items[idx]['quantity'] = (items[idx]['quantity'] as double) + (result['quantity'] as double);
        items[idx]['unit_price'] = result['unit_price'];
      } else { items.add(result); }
      paid.text = total.toStringAsFixed(2);
    });
  }

  Future<void> save() async {
    if (warehouseId == null) { ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('أنشئ مخزنًا أولًا من الإعدادات'))); return; }
    if (items.isEmpty) { ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('أضف صنفًا واحدًا على الأقل'))); return; }
    final amount = paidAmount;
    if (double.tryParse(shipping.text.trim()) == null || shippingAmount < 0 || double.tryParse(paid.text.trim()) == null || amount < 0 || amount > total || (paymentMethod == 'credit' && amount > 0)) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('مبلغ التحصيل يجب أن يكون بين صفر وإجمالي الفاتورة'))); return;
    }
    if (amount > 0 && cashboxId == null) { ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('أنشئ خزينة من الإعدادات قبل تسجيل التحصيل'))); return; }
    setState(() => saving = true);
    try {
      final res = await db.rpc('post_sales_invoice_with_shipping', params: {
        'p_warehouse_id': warehouseId, 'p_customer_id': customerId,
        'p_invoice_date': DateTime.now().toUtc().toIso8601String(), 'p_due_date': null,
        'p_notes': notes.text.trim().isEmpty ? null : notes.text.trim(),
        'p_items': items.map((i) => {'product_id': i['product_id'], 'quantity': i['quantity'], 'unit_price': i['unit_price'], 'discount_amount': i['discount_amount'], 'tax_amount': i['tax_amount']}).toList(),
        'p_paid_amount': amount, 'p_cashbox_id': amount > 0 ? cashboxId : null, 'p_payment_method': paymentMethod, 'p_shipping_amount': shippingAmount,
      });
      if (!mounted) return;
      setState(() { items.clear(); notes.clear(); paid.text = '0'; shipping.text = '0'; });
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('تم ترحيل فاتورة رقم ${res['invoice_number']} بإجمالي ${money(res['total'] as num)}')));
      await load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('فشل حفظ الفاتورة: $e')));
    } finally { if (mounted) setState(() => saving = false); }
  }



  Future<void> voidInvoice(Map<String, dynamic> invoice) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('إلغاء فاتورة المبيعات'),
          content: Text('سيتم عكس حركة المخزون والتحصيل المرتبط بالفاتورة رقم ${invoice['invoice_number']} مع الاحتفاظ بسجلها. هل تريد المتابعة؟'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('رجوع')),
            FilledButton.tonal(onPressed: () => Navigator.pop(ctx, true), child: const Text('إلغاء الفاتورة')),
          ],
        ),
      ),
    );
    if (confirm != true || !mounted) return;
    try {
      await db.rpc('void_sales_invoice', params: {'p_invoice_id': invoice['id']});
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('تم إلغاء الفاتورة وعكس أثرها')));
      await load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('تعذر إلغاء الفاتورة: $e')));
    }
  }


  Future<void> editInvoice(Map<String, dynamic> invoice) async {
    try {
      final raw = await db.from('sales_invoice_items')
          .select('product_id,quantity,unit_price,discount_amount,tax_amount,products(name)')
          .eq('invoice_id', invoice['id']);
      final draft = List<Map<String, dynamic>>.from(raw.map((row) => {
        'product_id': row['product_id'].toString(),
        'name': ((row['products'] as Map?)?['name'] ?? 'صنف').toString(),
        'quantity': (row['quantity'] as num).toDouble(),
        'unit_price': (row['unit_price'] as num).toDouble(),
        'discount_amount': (row['discount_amount'] as num).toDouble(),
        'tax_amount': (row['tax_amount'] as num).toDouble(),
      }));
      String? selectedWarehouse = invoice['warehouse_id']?.toString();
      String? selectedCustomer = invoice['customer_id']?.toString();
      final shippingCtrl = TextEditingController(text: (invoice['shipping_amount'] ?? 0).toString());
      final notesCtrl = TextEditingController(text: invoice['notes']?.toString() ?? '');
      final formKey = GlobalKey<FormState>();
      final saved = await showDialog<bool>(context: context, builder: (ctx) => StatefulBuilder(builder: (ctx, setDialog) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: Text('تعديل فاتورة المبيعات #${invoice['invoice_number']}'),
          content: SizedBox(width: 620, child: SingleChildScrollView(child: Form(key: formKey, child: Column(
            mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              DropdownButtonFormField<String>(value: selectedWarehouse, isExpanded: true, decoration: const InputDecoration(labelText: 'المخزن'),
                items: warehouses.map((w) => DropdownMenuItem(value: w['id'].toString(), child: Text(w['name'].toString()))).toList(),
                onChanged: (v) => setDialog(() => selectedWarehouse = v)),
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(value: selectedCustomer, isExpanded: true, decoration: const InputDecoration(labelText: 'العميل'),
                items: [const DropdownMenuItem<String>(value: null, child: Text('بيع نقدي بدون تحديد عميل')), ...customers.map((x) => DropdownMenuItem(value: x['id'].toString(), child: Text(x['name'].toString())))],
                onChanged: (v) => setDialog(() => selectedCustomer = v)),
              const SizedBox(height: 8),
              TextFormField(controller: notesCtrl, decoration: const InputDecoration(labelText: 'ملاحظات')),
              const SizedBox(height: 8),
              TextFormField(controller: shippingCtrl, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'الشحن')),
              const Divider(height: 24),
              const Text('سيتم الحفاظ على التحصيلات المسجلة. لا يمكن تقليل إجمالي الفاتورة عن المبلغ المحصل بالفعل.', style: TextStyle(fontSize: 12)),
              const SizedBox(height: 8),
              ...draft.asMap().entries.map((entry) {
                final index = entry.key, line = entry.value;
                return Card(child: Padding(padding: const EdgeInsets.all(8), child: Column(children: [
                  DropdownButtonFormField<String>(value: line['product_id'] as String, isExpanded: true, decoration: const InputDecoration(labelText: 'الصنف'),
                    items: products.map((p) => DropdownMenuItem(value: p['id'].toString(), child: Text(p['name'].toString(), overflow: TextOverflow.ellipsis))).toList(),
                    onChanged: (v) => setDialog(() { if (v != null) { line['product_id'] = v; line['name'] = products.firstWhere((p) => p['id'].toString() == v)['name']; } })),
                  Row(children: [
                    Expanded(child: TextFormField(key: ValueKey('sq$index'), initialValue: line['quantity'].toString(), keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'الكمية'),
                      onChanged: (v) => line['quantity'] = double.tryParse(v) ?? 0)),
                    const SizedBox(width: 8),
                    Expanded(child: TextFormField(key: ValueKey('sp$index'), initialValue: line['unit_price'].toString(), keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'سعر الوحدة'),
                      onChanged: (v) => line['unit_price'] = double.tryParse(v) ?? -1)),
                    IconButton(tooltip: 'حذف الصنف', onPressed: () => setDialog(() => draft.removeAt(index)), icon: const Icon(Icons.delete_outline, color: Colors.red)),
                  ]),
                ])));
              }),
              OutlinedButton.icon(onPressed: products.isEmpty ? null : () => setDialog(() => draft.add({
                'product_id': products.first['id'].toString(), 'name': products.first['name'].toString(),
                'quantity': 1.0, 'unit_price': (products.first['sale_price'] as num?)?.toDouble() ?? 0.0,
                'discount_amount': 0.0, 'tax_amount': 0.0,
              })), icon: const Icon(Icons.add), label: const Text('إضافة صنف')),
            ],
          )))),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('إلغاء')),
            FilledButton(onPressed: () async {
              final ship = double.tryParse(shippingCtrl.text.trim());
              if (selectedWarehouse == null || draft.isEmpty || ship == null || ship < 0 ||
                  draft.any((x) => (x['quantity'] as num) <= 0 || (x['unit_price'] as num) < 0)) {
                ScaffoldMessenger.of(ctx).showSnackBar(const SnackBar(content: Text('راجع بيانات الأصناف والشحن')));
                return;
              }
              try {
                await db.rpc('update_sales_invoice', params: {
                  'p_invoice_id': invoice['id'], 'p_warehouse_id': selectedWarehouse,
                  'p_customer_id': selectedCustomer, 'p_invoice_date': invoice['invoice_date'],
                  'p_due_date': invoice['due_date'], 'p_notes': notesCtrl.text.trim(),
                  'p_shipping_amount': ship,
                  'p_items': draft.map((x) => {'product_id': x['product_id'], 'quantity': x['quantity'],
                    'unit_price': x['unit_price'], 'discount_amount': x['discount_amount'], 'tax_amount': x['tax_amount']}).toList(),
                });
                if (ctx.mounted) Navigator.pop(ctx, true);
              } catch (e) {
                if (ctx.mounted) ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(content: Text('تعذر تعديل الفاتورة: $e')));
              }
            }, child: const Text('حفظ التعديلات')),
          ],
        ),
      )));
      shippingCtrl.dispose(); notesCtrl.dispose();
      if (saved == true && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('تم تعديل الفاتورة مع الاحتفاظ برقمها')));
        await load();
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('تعذر فتح التعديل: $e')));
    }
  }

  Future<void> showInvoiceDetails(Map<String, dynamic> invoice) async {
    try {
      final invoiceId = invoice['id'].toString();
      final result = await Future.wait([
        db.from('sales_invoice_items').select('id,product_id,quantity,unit_price,unit_cost,discount_amount,tax_amount,line_total,products(name)').eq('invoice_id', invoiceId),
        db.from('sales_return_items').select('quantity,unit_cost,line_total,sales_returns!inner(sales_invoice_id)').eq('sales_returns.sales_invoice_id', invoiceId),
      ]);
      final lines = List<Map<String, dynamic>>.from(result[0]);
      final returned = List<Map<String, dynamic>>.from(result[1]);
      double n(dynamic v) => (v as num?)?.toDouble() ?? 0;
      final soldProfit = lines.fold<double>(0, (sum, line) {
        final qty = n(line['quantity']);
        final cost = n(line['unit_cost']) * qty;
        final revenueExTax = n(line['line_total']) - n(line['tax_amount']);
        return sum + revenueExTax - cost;
      });
      final returnedProfit = returned.fold<double>(0, (sum, line) =>
        sum + n(line['line_total']) - (n(line['unit_cost']) * n(line['quantity'])));
      final profit = soldProfit - returnedProfit;
      if (!mounted) return;
      await showDialog<void>(context: context, builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: Text('تفاصيل وربح فاتورة #${invoice['invoice_number']}'),
          content: SizedBox(width: 560, child: SingleChildScrollView(child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('إجمالي الفاتورة: ${money(n(invoice['total']))}'),
              const SizedBox(height: 6),
              Text('تكلفة البضاعة: ${money(lines.fold<double>(0, (sum, x) => sum + n(x['quantity']) * n(x['unit_cost'])))}'),
              Text('ربح الفاتورة بعد خصم المرتجعات: ${money(profit)}',
                style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                  color: profit >= 0 ? Colors.green.shade700 : Colors.red.shade700)),
              const Divider(height: 24),
              const Text('تفاصيل الأصناف', style: TextStyle(fontWeight: FontWeight.bold)),
              ...lines.map((line) {
                final qty = n(line['quantity']);
                final revenue = n(line['line_total']) - n(line['tax_amount']);
                final cost = qty * n(line['unit_cost']);
                final lineProfit = revenue - cost;
                return ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(((line['products'] as Map?)?['name'] ?? 'صنف').toString()),
                  subtitle: Text('الكمية: ${formatMoney(qty)} • التكلفة: ${money(cost)}'),
                  trailing: Text(money(lineProfit), style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: lineProfit >= 0 ? Colors.green.shade700 : Colors.red.shade700)),
                );
              }),
              if (returned.isNotEmpty)
                Text('تم احتساب ${returned.length} بند/بنود مرتجعة ضمن صافي الربح.',
                  style: const TextStyle(fontSize: 12)),
              const SizedBox(height: 8),
              const Text('الربح هنا ربح إجمالي قبل المصروفات التشغيلية، ويُحسب من تكلفة الصنف المسجلة وقت الفاتورة.',
                style: TextStyle(fontSize: 12)),
            ],
          ))),
          actions: [
            OutlinedButton.icon(onPressed: () { Navigator.pop(ctx); editInvoice(invoice); }, icon: const Icon(Icons.edit_outlined), label: const Text('تعديل الفاتورة')),
            OutlinedButton.icon(
              onPressed: () async {
                try {
                  await printSalesInvoice(invoice: {...invoice, 'customer': invoice['customers']}, lines: lines);
                } catch (e) {
                  if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('تعذرت طباعة الفاتورة: $e')));
                }
              },
              icon: const Icon(Icons.print_outlined), label: const Text('طباعة PDF'),
            ),
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('إغلاق')),
          ],
        ),
      ));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('تعذر حساب ربح الفاتورة: $e')));
    }
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
    if (loading) const LinearProgressIndicator(),
    if (error != null) Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
    Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text('فاتورة مبيعات جديدة', style: Theme.of(context).textTheme.titleLarge),
      const SizedBox(height: 12),
      DropdownButtonFormField<String>(value: warehouseId, isExpanded: true, decoration: const InputDecoration(labelText: 'المخزن *'), items: warehouses.map((w) => DropdownMenuItem(value: w['id'].toString(), child: Text(w['name'].toString()))).toList(), onChanged: (v) => setState(() => warehouseId = v)),
      const SizedBox(height: 10),
      DropdownButtonFormField<String>(value: customerId, isExpanded: true, decoration: const InputDecoration(labelText: 'العميل (اختياري)'), items: [const DropdownMenuItem<String>(value: null, child: Text('بيع نقدي بدون تحديد عميل')), ...customers.map((c) => DropdownMenuItem(value: c['id'].toString(), child: Text(c['name'].toString())))], onChanged: (v) => setState(() => customerId = v)),
      const SizedBox(height: 10),
      TextField(controller: notes, decoration: const InputDecoration(labelText: 'ملاحظات')),
      const SizedBox(height: 10),
      TextField(controller: shipping, onChanged: (_) => setState(() { if (paidAmount > total) paid.text = total.toStringAsFixed(2); }), keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'مبلغ الشحن', helperText: 'يضاف للمبلغ المطلوب من العميل ولا يدخل في حساب الربح')),
      const SizedBox(height: 12),
      OutlinedButton.icon(onPressed: addItem, icon: const Icon(Icons.add), label: const Text('إضافة صنف')),
      if (items.isNotEmpty) ...[
        const SizedBox(height: 8),
        ...items.asMap().entries.map((e) => ListTile(
          contentPadding: EdgeInsets.zero, title: Text(e.value['name'].toString()),
          subtitle: Text('${e.value['quantity']} × ${money(e.value['unit_price'])}'),
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            Text(money((e.value['quantity'] as double) * (e.value['unit_price'] as double))),
            IconButton(onPressed: () => setState(() { items.removeAt(e.key); if (paidAmount > total) paid.text = total.toStringAsFixed(2); }), icon: const Icon(Icons.delete_outline)),
          ]),
        )),
        const Divider(),
        Align(alignment: Alignment.centerLeft, child: Text('إجمالي الأصناف: ${money(itemsTotal)} • الشحن: ${money(shippingAmount)} • المطلوب: ${money(total)}', style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold))),
      ],
      const SizedBox(height: 12),
      TextField(controller: paid, onChanged: (_) => setState(() {}), keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'المبلغ المحصّل الآن', helperText: 'صفر يعني أن الفاتورة آجلة بالكامل')),
      const SizedBox(height: 10),
      DropdownButtonFormField<String>(value: paymentMethod, decoration: const InputDecoration(labelText: 'طريقة التحصيل'), items: const [
        DropdownMenuItem(value: 'cash', child: Text('كاش')), DropdownMenuItem(value: 'card', child: Text('فيزا')),
        DropdownMenuItem(value: 'instapay', child: Text('إنستا باي')), DropdownMenuItem(value: 'wallet', child: Text('محفظة')),
        DropdownMenuItem(value: 'credit', child: Text('أجل')),
      ], onChanged: (v) => setState(() { paymentMethod = v ?? 'cash'; if (paymentMethod == 'credit') paid.text = '0'; else if (paidAmount == 0 && items.isNotEmpty) paid.text = total.toStringAsFixed(2); })),
      if (paidAmount > 0) ...[
        const SizedBox(height: 10),
        DropdownButtonFormField<String>(value: cashboxId, isExpanded: true, decoration: const InputDecoration(labelText: 'الخزينة المستقبلة *'), items: cashboxes.map((c) => DropdownMenuItem(value: c['id'].toString(), child: Text(c['name'].toString()))).toList(), onChanged: (v) => setState(() => cashboxId = v)),
      ],
      const SizedBox(height: 12),
      FilledButton.icon(onPressed: saving ? null : save, icon: saving ? const SizedBox(width: 18,height: 18,child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.check_circle_outline), label: Text(saving ? 'جارٍ ترحيل الفاتورة...' : 'حفظ وترحيل فاتورة البيع')),
      const SizedBox(height: 6),
      const Text('عند الترحيل يتم خصم الكمية من المخزن وتسجيل التحصيل بالخزينة تلقائيًا. يمنع النظام بيع كمية أكبر من المتاح.', style: TextStyle(fontSize: 12)),
    ]))),
    const SizedBox(height: 16),
    Text('آخر فواتير المبيعات', style: Theme.of(context).textTheme.titleLarge),
    const SizedBox(height: 8),
    if (invoices.isEmpty && !loading) const Text('لا توجد فواتير مبيعات حتى الآن.')
    else ...invoices.map((i) => Card(child: Column(
      children: [
        ListTile(
          leading: const Icon(Icons.receipt_long_outlined),
          title: Text('فاتورة رقم ${i['invoice_number']}'),
          subtitle: Text('${(i['customers'] as Map?)?['name'] ?? 'بيع نقدي'} • ${(i['warehouses'] as Map?)?['name'] ?? ''} • ${i['payment_status'] == 'paid' ? 'مدفوعة' : i['payment_status'] == 'partial' ? 'مدفوعة جزئيًا' : 'آجلة'}'),
          trailing: Text(money((i['total'] as num?) ?? 0)),
          onTap: () => showInvoiceDetails(i),
        ),
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            TextButton.icon(
              onPressed: () => editInvoice(i),
              icon: const Icon(Icons.edit_outlined),
              label: const Text('تعديل الفاتورة'),
            ),
            const SizedBox(width: 8),
            TextButton.icon(
              onPressed: () => voidInvoice(i),
              icon: const Icon(Icons.delete_outline, color: Colors.red),
              label: const Text('إلغاء الفاتورة', style: TextStyle(color: Colors.red)),
            ),
          ]),
        ),
      ],
    ))),
  ]));
}

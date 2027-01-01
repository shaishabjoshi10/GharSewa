import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../main.dart';
import '../services/admin_service.dart';

class AdminPricesTab extends StatefulWidget {
  final String accessToken;
  const AdminPricesTab({super.key, required this.accessToken});

  @override
  State<AdminPricesTab> createState() => _AdminPricesTabState();
}

class _AdminPricesTabState extends State<AdminPricesTab> {
  Map<String, dynamic>? _prices;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final prices = await AdminService.getPrices(accessToken: widget.accessToken);
      if (mounted) setState(() { _prices = prices; _error = null; });
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
  }

  Future<void> _edit(String title, num current, {String? category, String? jobName}) async {
    var text = current.round().toString();
    final price = await showDialog<int>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: TextFormField(
          initialValue: text,
          autofocus: true,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: const InputDecoration(prefixText: 'Rs. ', labelText: 'New price'),
          onChanged: (value) => text = value,
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, int.tryParse(text) ?? 0),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (price == null || !mounted) return;
    var message = 'Price updated.';
    if (price < 1 || price > 1000000) {
      message = 'Enter a price from Rs. 1 to Rs. 1,000,000.';
    } else {
      try {
        final prices = await AdminService.updatePrice(
          accessToken: widget.accessToken,
          category: category,
          jobName: jobName,
          price: price,
        );
        if (mounted) setState(() => _prices = prices);
      } catch (e) {
        message = e.toString();
      }
    }
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Widget _row(String name, num price, VoidCallback onTap) => ListTile(
    title: Text(name),
    trailing: Row(mainAxisSize: MainAxisSize.min, children: [
      Text('Rs. ${price.round()}', style: const TextStyle(fontWeight: FontWeight.w700, color: kPrimaryGreen)),
      const SizedBox(width: 10),
      const Icon(Icons.edit_outlined, size: 18),
    ]),
    onTap: onTap,
  );

  @override
  Widget build(BuildContext context) {
    final prices = _prices;
    if (prices == null) {
      return Center(
        child: _error == null
            ? const CircularProgressIndicator()
            : Column(mainAxisSize: MainAxisSize.min, children: [
                Text(_error!, textAlign: TextAlign.center),
                TextButton(onPressed: _load, child: const Text('Retry')),
              ]),
      );
    }
    final charge = prices['emergency_minimum_visit_charge'] as num;
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(padding: const EdgeInsets.all(12), children: [
        Card(child: _row('Emergency minimum visit charge', charge,
            () => _edit('Emergency visit charge', charge))),
        for (final category in prices['categories'] as List<dynamic>)
          Card(
            child: ExpansionTile(
              title: Text(category['service_category'] as String,
                  style: const TextStyle(fontWeight: FontWeight.w700)),
              children: [
                for (final job in category['jobs'] as List<dynamic>)
                  _row(job['name'] as String, job['price'] as num, () => _edit(
                    job['name'] as String,
                    job['price'] as num,
                    category: category['service_category'] as String,
                    jobName: job['name'] as String,
                  )),
              ],
            ),
          ),
      ]),
    );
  }
}

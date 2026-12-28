import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';

void main() => runApp(const DayTraderApp());

class DayTraderApp extends StatelessWidget {
  const DayTraderApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Day Trader',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff175cd3)),
        useMaterial3: true,
        scaffoldBackgroundColor: const Color(0xfff7f9fc),
        cardTheme: const CardThemeData(margin: EdgeInsets.zero),
      ),
      home: const TraderShell(),
    );
  }
}

class TraderShell extends StatefulWidget {
  const TraderShell({super.key});

  @override
  State<TraderShell> createState() => _TraderShellState();
}

class _TraderShellState extends State<TraderShell> {
  int _tab = 0;
  final TradeState state = TradeState();

  @override
  Widget build(BuildContext context) {
    final pages = <Widget>[
      DashboardPage(state: state),
      ScannerPage(state: state),
      PlanPage(state: state),
      RiskPage(state: state),
      BrokerPage(state: state),
    ];

    return Scaffold(
      appBar: AppBar(
        title: const Text('Day Trader'),
        actions: [
          IconButton(
            tooltip: 'Pengaturan',
            onPressed: () => _showSettings(context),
            icon: const Icon(Icons.settings_outlined),
          ),
        ],
      ),
      body: SafeArea(child: pages[_tab]),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (index) => setState(() => _tab = index),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.dashboard_outlined), selectedIcon: Icon(Icons.dashboard), label: 'Home'),
          NavigationDestination(icon: Icon(Icons.manage_search_outlined), selectedIcon: Icon(Icons.manage_search), label: 'Scanner'),
          NavigationDestination(icon: Icon(Icons.track_changes_outlined), selectedIcon: Icon(Icons.track_changes), label: 'Plan'),
          NavigationDestination(icon: Icon(Icons.shield_outlined), selectedIcon: Icon(Icons.shield), label: 'Risk'),
          NavigationDestination(icon: Icon(Icons.account_balance_outlined), selectedIcon: Icon(Icons.account_balance), label: 'Broker'),
        ],
      ),
    );
  }

  void _showSettings(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => const Padding(
        padding: EdgeInsets.fromLTRB(20, 8, 20, 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Keamanan', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            SizedBox(height: 8),
            Text('Kunci Alpaca tidak disimpan di APK. Gunakan backend milikmu dengan secret manager dan autentikasi pengguna.'),
            SizedBox(height: 16),
            Text('Mode broker: belum terhubung', style: TextStyle(fontWeight: FontWeight.w600)),
            SizedBox(height: 4),
            Text('Order live tetap memerlukan konfirmasi eksplisit untuk ticket yang sama.'),
          ],
        ),
      ),
    );
  }
}

class TradeState extends ChangeNotifier {
  final Map<String, Quote> quotes = {};
  String selectedTicker = 'TSLA';
  double entry = 0;
  double stop = 0;
  double target = 0;
  double accountSize = 5000;
  double maxLoss = 50;
  int shares = 0;
  bool riskPassed = false;
  String? error;

  void selectTicker(String ticker) {
    selectedTicker = ticker.toUpperCase();
    notifyListeners();
  }

  void setPlan({required double entry, required double stop, required double target}) {
    this.entry = entry;
    this.stop = stop;
    this.target = target;
    final riskPerShare = entry - stop;
    shares = riskPerShare > 0 ? (maxLoss / riskPerShare).floor() : 0;
    riskPassed = false;
    notifyListeners();
  }

  double get riskPerShare => entry - stop;
  double get rewardPerShare => target - entry;
  double get rewardRisk => riskPerShare > 0 ? rewardPerShare / riskPerShare : 0;
  double get maxPlannedLoss => riskPerShare * shares;
  double get orderValue => entry * shares;
}

class Quote {
  const Quote({required this.symbol, required this.price, required this.changePercent, required this.asOf});
  final String symbol;
  final double price;
  final double changePercent;
  final DateTime asOf;
}

class YahooService {
  Future<Quote> quote(String ticker) async {
    final uri = Uri.https('query1.finance.yahoo.com', '/v8/finance/chart/${ticker.toUpperCase()}', {
      'range': '1d',
      'interval': '5m',
      'includePrePost': 'true',
    });
    final response = await http.get(uri, headers: {'User-Agent': 'DayTraderMobile/0.1'});
    if (response.statusCode != 200) {
      throw Exception('Yahoo Finance HTTP ${response.statusCode}');
    }
    final root = jsonDecode(response.body) as Map<String, dynamic>;
    final result = ((root['chart'] as Map<String, dynamic>)['result'] as List?)?.first as Map<String, dynamic>?;
    if (result == null) throw Exception('Ticker tidak ditemukan: $ticker');
    final meta = result['meta'] as Map<String, dynamic>;
    final price = (meta['regularMarketPrice'] as num?)?.toDouble();
    final previous = (meta['previousClose'] as num?)?.toDouble();
    if (price == null || previous == null || previous == 0) throw Exception('Quote tidak lengkap: $ticker');
    return Quote(
      symbol: ticker.toUpperCase(),
      price: price,
      changePercent: ((price - previous) / previous) * 100,
      asOf: DateTime.now(),
    );
  }
}

class PagePadding extends StatelessWidget {
  const PagePadding({required this.child, super.key});
  final Widget child;
  @override
  Widget build(BuildContext context) => SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        child: child,
      );
}

class DashboardPage extends StatefulWidget {
  const DashboardPage({required this.state, super.key});
  final TradeState state;
  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage> {
  bool loading = false;
  String? message;

  Future<void> refresh() async {
    setState(() { loading = true; message = null; });
    try {
      for (final ticker in ['TSLA', 'AAPL', 'NVDA']) {
        widget.state.quotes[ticker] = await YahooService().quote(ticker);
      }
      widget.state.notifyListeners();
    } catch (e) {
      setState(() => message = 'Gagal mengambil quote: $e');
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  void initState() {
    super.initState();
    refresh();
  }

  @override
  Widget build(BuildContext context) {
    return PagePadding(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Morning brief', style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
            Text('Data Yahoo Finance tertunda'),
          ]),
          IconButton(onPressed: loading ? null : refresh, icon: loading ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.refresh)),
        ]),
        if (message != null) ...[
          const SizedBox(height: 12),
          Notice(text: message!, danger: true),
        ],
        const SizedBox(height: 16),
        const SectionTitle('Watchlist'),
        const SizedBox(height: 8),
        ListenableBuilder(
          listenable: widget.state,
          builder: (context, _) => Column(
            children: widget.state.quotes.values.map((quote) => QuoteTile(quote: quote, onTap: () => widget.state.selectTicker(quote.symbol))).toList(),
          ),
        ),
        const SizedBox(height: 16),
        const SectionTitle('Alur trade'),
        const SizedBox(height: 8),
        const WorkflowCard(),
      ]),
    );
  }
}

class ScannerPage extends StatefulWidget {
  const ScannerPage({required this.state, super.key});
  final TradeState state;
  @override
  State<ScannerPage> createState() => _ScannerPageState();
}

class _ScannerPageState extends State<ScannerPage> {
  final controller = TextEditingController(text: 'TSLA,AAPL,NVDA');
  bool loading = false;
  String? error;

  Future<void> scan() async {
    setState(() { loading = true; error = null; });
    try {
      final tickers = controller.text.split(',').map((x) => x.trim().toUpperCase()).where((x) => x.isNotEmpty).take(20);
      for (final ticker in tickers) {
        widget.state.quotes[ticker] = await YahooService().quote(ticker);
      }
      widget.state.notifyListeners();
    } catch (e) {
      setState(() => error = '$e');
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PagePadding(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Text('Scanner', style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
      const Text('Quote nyata tertunda. Setup lanjutan perlu backend scanner.'),
      const SizedBox(height: 16),
      TextField(controller: controller, decoration: const InputDecoration(labelText: 'Ticker', hintText: 'TSLA,AAPL,NVDA', border: OutlineInputBorder())),
      const SizedBox(height: 10),
      FilledButton.icon(onPressed: loading ? null : scan, icon: const Icon(Icons.search), label: Text(loading ? 'Scanning...' : 'Scan watchlist')),
      if (error != null) ...[const SizedBox(height: 12), Notice(text: error!, danger: true)],
      const SizedBox(height: 16),
      ListenableBuilder(
        listenable: widget.state,
        builder: (context, _) => Column(children: widget.state.quotes.values.map((q) => QuoteTile(quote: q, onTap: () => widget.state.selectTicker(q.symbol))).toList()),
      ),
    ]));
  }
}

class PlanPage extends StatefulWidget {
  const PlanPage({required this.state, super.key});
  final TradeState state;
  @override
  State<PlanPage> createState() => _PlanPageState();
}

class _PlanPageState extends State<PlanPage> {
  late final TextEditingController entry;
  late final TextEditingController stop;
  late final TextEditingController target;

  @override
  void initState() {
    super.initState();
    final q = widget.state.quotes[widget.state.selectedTicker]?.price ?? 100;
    entry = TextEditingController(text: q.toStringAsFixed(2));
    stop = TextEditingController(text: (q * .98).toStringAsFixed(2));
    target = TextEditingController(text: (q * 1.04).toStringAsFixed(2));
  }

  @override
  void dispose() {
    entry.dispose(); stop.dispose(); target.dispose(); super.dispose();
  }

  void save() {
    final e = double.tryParse(entry.text);
    final s = double.tryParse(stop.text);
    final t = double.tryParse(target.text);
    if (e == null || s == null || t == null || s >= e || t <= e) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Plan tidak valid: stop harus di bawah entry, target di atas entry.')));
      return;
    }
    widget.state.setPlan(entry: e, stop: s, target: t);
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    return PagePadding(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Trade plan · ${state.selectedTicker}', style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
      const Text('Tetapkan exit sebelum order.'),
      const SizedBox(height: 16),
      Row(children: [Expanded(child: NumberField(label: 'Entry', controller: entry)), const SizedBox(width: 8), Expanded(child: NumberField(label: 'Stop', controller: stop)), const SizedBox(width: 8), Expanded(child: NumberField(label: 'Target', controller: target))]),
      const SizedBox(height: 12),
      FilledButton(onPressed: save, child: const Text('Simpan plan')),
      const SizedBox(height: 20),
      ListenableBuilder(listenable: state, builder: (context, _) => PlanSummary(state: state)),
    ]));
  }
}

class RiskPage extends StatelessWidget {
  const RiskPage({required this.state, super.key});
  final TradeState state;
  @override
  Widget build(BuildContext context) {
    return PagePadding(child: ListenableBuilder(listenable: state, builder: (context, _) {
      final hasPlan = state.entry > 0 && state.stop > 0 && state.target > 0;
      final checks = <_RiskCheck>[
        _RiskCheck('Stop tersedia', hasPlan && state.stop < state.entry),
        _RiskCheck('Reward:risk minimal 2.0R', state.rewardRisk >= 2),
        _RiskCheck('Maksimum loss ≤ USD ${state.maxLoss.toStringAsFixed(0)}', state.maxPlannedLoss <= state.maxLoss && state.shares > 0),
        _RiskCheck('Order value ≤ account', state.orderValue <= state.accountSize),
      ];
      final pass = checks.every((x) => x.pass);
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Risk gate', style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
        const Text('Order live tidak boleh melewati gate ini.'),
        const SizedBox(height: 16),
        Card(color: pass ? const Color(0xffe8f7ee) : const Color(0xfffff1f0), child: Padding(padding: const EdgeInsets.all(16), child: Row(children: [Icon(pass ? Icons.check_circle : Icons.block, color: pass ? Colors.green : Colors.red), const SizedBox(width: 10), Text(pass ? 'PASS — siap ditinjau' : 'BLOCK — perbaiki plan', style: const TextStyle(fontWeight: FontWeight.bold))]))),
        const SizedBox(height: 12),
        ...checks.map((check) => ListTile(leading: Icon(check.pass ? Icons.check : Icons.close, color: check.pass ? Colors.green : Colors.red), title: Text(check.label), contentPadding: EdgeInsets.zero)),
      ]);
    }));
  }
}

class BrokerPage extends StatelessWidget {
  const BrokerPage({required this.state, super.key});
  final TradeState state;
  @override
  Widget build(BuildContext context) {
    return PagePadding(child: ListenableBuilder(listenable: state, builder: (context, _) {
      final canReview = state.shares > 0 && state.rewardRisk >= 2 && state.maxPlannedLoss <= state.maxLoss;
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Broker', style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
        const Text('Alpaca live memerlukan backend aman dan konfirmasi ticket.'),
        const SizedBox(height: 16),
        Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Order ticket', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 12),
          Text('BUY ${state.shares} ${state.selectedTicker} @ ${state.entry.toStringAsFixed(2)}'),
          Text('Stop ${state.stop.toStringAsFixed(2)} · Target ${state.target.toStringAsFixed(2)}'),
          Text('Max loss USD ${state.maxPlannedLoss.toStringAsFixed(2)}'),
        ]))),
        const SizedBox(height: 12),
        FilledButton.icon(onPressed: canReview ? () => _confirm(context) : null, icon: const Icon(Icons.lock_outline), label: const Text('Review sebelum kirim')),
        const SizedBox(height: 12),
        const Notice(text: 'Belum ada order yang dikirim. Kunci broker harus berada di backend, bukan di aplikasi Android.'),
      ]);
    }));
  }

  Future<void> _confirm(BuildContext context) async {
    final approved = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: const Text('Konfirmasi order live'),
      content: Text('Kirim order BUY ${state.shares} ${state.selectedTicker} dengan stop ${state.stop.toStringAsFixed(2)} dan target ${state.target.toStringAsFixed(2)} ke Alpaca live?'),
      actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Batal')), FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Saya setuju'))],
    ));
    if (approved == true && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Backend broker belum dikonfigurasi. Tidak ada order dikirim.')));
    }
  }
}

class PlanSummary extends StatelessWidget {
  const PlanSummary({required this.state, super.key});
  final TradeState state;
  @override
  Widget build(BuildContext context) => Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    const Text('Ringkasan', style: TextStyle(fontWeight: FontWeight.bold)),
    const SizedBox(height: 8),
    Text('Risk/share: USD ${state.riskPerShare.toStringAsFixed(2)}'),
    Text('Reward/share: USD ${state.rewardPerShare.toStringAsFixed(2)}'),
    Text('Reward:risk: ${state.rewardRisk.toStringAsFixed(2)}R'),
    Text('Sizing: ${state.shares} shares · max loss USD ${state.maxPlannedLoss.toStringAsFixed(2)}'),
  ])));
}

class QuoteTile extends StatelessWidget {
  const QuoteTile({required this.quote, required this.onTap, super.key});
  final Quote quote;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final positive = quote.changePercent >= 0;
    return Card(margin: const EdgeInsets.only(bottom: 8), child: ListTile(onTap: onTap, title: Text(quote.symbol, style: const TextStyle(fontWeight: FontWeight.bold)), subtitle: Text(DateFormat('HH:mm:ss').format(quote.asOf)), trailing: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [Text(quote.price.toStringAsFixed(2), style: const TextStyle(fontWeight: FontWeight.bold)), Text('${positive ? '+' : ''}${quote.changePercent.toStringAsFixed(2)}%', style: TextStyle(color: positive ? Colors.green : Colors.red))])));
  }
}

class WorkflowCard extends StatelessWidget {
  const WorkflowCard({super.key});
  @override
  Widget build(BuildContext context) => Card(child: Padding(padding: const EdgeInsets.all(16), child: Wrap(spacing: 8, runSpacing: 8, children: const [
    Chip(avatar: Icon(Icons.search, size: 16), label: Text('Scan')),
    Chip(avatar: Icon(Icons.newspaper, size: 16), label: Text('News')),
    Chip(avatar: Icon(Icons.login, size: 16), label: Text('Entry')),
    Chip(avatar: Icon(Icons.exit_to_app, size: 16), label: Text('Exit')),
    Chip(avatar: Icon(Icons.shield, size: 16), label: Text('Risk')),
    Chip(avatar: Icon(Icons.account_balance, size: 16), label: Text('Broker')),
  ])));
}

class SectionTitle extends StatelessWidget {
  const SectionTitle(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) => Text(text, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold));
}

class NumberField extends StatelessWidget {
  const NumberField({required this.label, required this.controller, super.key});
  final String label;
  final TextEditingController controller;
  @override
  Widget build(BuildContext context) => TextField(controller: controller, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(labelText: label, border: const OutlineInputBorder()));
}

class Notice extends StatelessWidget {
  const Notice({required this.text, this.danger = false, super.key});
  final String text;
  final bool danger;
  @override
  Widget build(BuildContext context) => Card(color: danger ? const Color(0xfffff1f0) : const Color(0xffeef4ff), child: Padding(padding: const EdgeInsets.all(12), child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [Icon(danger ? Icons.error_outline : Icons.info_outline, size: 20), const SizedBox(width: 8), Expanded(child: Text(text))])));
}

class _RiskCheck {
  const _RiskCheck(this.label, this.pass);
  final String label;
  final bool pass;
}

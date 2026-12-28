import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';

const String apiBaseUrl = String.fromEnvironment(
  'API_BASE_URL',
  defaultValue: 'https://YOUR-MT5-BRIDGE.example.com',
);

void main() => runApp(const ForexTraderApp());

class ForexTraderApp extends StatefulWidget {
  const ForexTraderApp({super.key});

  @override
  State<ForexTraderApp> createState() => _ForexTraderAppState();
}

class _ForexTraderAppState extends State<ForexTraderApp> {
  late final ForexState state;

  @override
  void initState() {
    super.initState();
    state = ForexState(api: ForexApi(apiBaseUrl));
  }

  @override
  void dispose() {
    state.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Forex MT5 Trader',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff175cd3)),
        useMaterial3: true,
        scaffoldBackgroundColor: const Color(0xfff7f9fc),
        cardTheme: const CardThemeData(margin: EdgeInsets.zero),
      ),
      home: ForexShell(state: state),
    );
  }
}

class ForexShell extends StatefulWidget {
  const ForexShell({required this.state, super.key});
  final ForexState state;

  @override
  State<ForexShell> createState() => _ForexShellState();
}

class _ForexShellState extends State<ForexShell> {
  int tab = 0;

  @override
  Widget build(BuildContext context) {
    final pages = <Widget>[
      OverviewPage(state: widget.state),
      MarketsPage(state: widget.state),
      PlanPage(state: widget.state),
      OrdersPage(state: widget.state),
      SettingsPage(state: widget.state),
    ];

    return Scaffold(
      appBar: AppBar(
        title: const Text('Forex MT5 Trader'),
        actions: [
          ListenableBuilder(
            listenable: widget.state,
            builder: (context, _) => Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ConnectionBadge(connected: widget.state.connected),
            ),
          ),
        ],
      ),
      body: SafeArea(child: pages[tab]),
      bottomNavigationBar: NavigationBar(
        selectedIndex: tab,
        onDestinationSelected: (value) => setState(() => tab = value),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.dashboard_outlined), selectedIcon: Icon(Icons.dashboard), label: 'Home'),
          NavigationDestination(icon: Icon(Icons.currency_exchange_outlined), selectedIcon: Icon(Icons.currency_exchange), label: 'Market'),
          NavigationDestination(icon: Icon(Icons.edit_note_outlined), selectedIcon: Icon(Icons.edit_note), label: 'Plan'),
          NavigationDestination(icon: Icon(Icons.receipt_long_outlined), selectedIcon: Icon(Icons.receipt_long), label: 'Orders'),
          NavigationDestination(icon: Icon(Icons.settings_outlined), selectedIcon: Icon(Icons.settings), label: 'Setup'),
        ],
      ),
    );
  }
}

class ForexState extends ChangeNotifier {
  ForexState({required this.api}) {
    _loadToken();
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => refresh());
  }

  final ForexApi api;
  final FlutterSecureStorage storage = const FlutterSecureStorage();
  final List<String> symbols = ['EURUSD', 'GBPUSD', 'USDJPY', 'XAUUSD'];
  final Map<String, ForexQuote> quotes = {};
  final List<ForexPosition> positions = [];
  Timer? _timer;
  String _token = '';
  bool connected = false;
  bool loading = false;
  String? error;
  String selectedSymbol = 'EURUSD';
  String selectedSide = 'buy';
  AccountSnapshot? account;
  OrderPreview? preview;

  String get token => _token;

  Future<void> _loadToken() async {
    _token = await storage.read(key: 'mt5_bridge_token') ?? '';
    notifyListeners();
    if (_token.isNotEmpty) await refresh();
  }

  Future<void> setToken(String value) async {
    _token = value.trim();
    if (_token.isEmpty) {
      await storage.delete(key: 'mt5_bridge_token');
    } else {
      await storage.write(key: 'mt5_bridge_token', value: _token);
    }
    error = null;
    notifyListeners();
    await refresh();
  }

  Future<void> refresh() async {
    if (_token.isEmpty || loading) return;
    loading = true;
    try {
      final nextQuotes = await api.getQuotes(symbols: symbols, token: _token);
      quotes
        ..clear()
        ..addEntries(nextQuotes.map((quote) => MapEntry(quote.symbol, quote)));
      account = await api.getAccount(token: _token);
      final nextPositions = await api.getPositions(token: _token);
      positions
        ..clear()
        ..addAll(nextPositions);
      connected = true;
      error = null;
    } catch (e) {
      connected = false;
      error = e.toString().replaceFirst('Exception: ', '');
    } finally {
      loading = false;
      notifyListeners();
    }
  }

  void selectSymbol(String symbol) {
    selectedSymbol = symbol;
    notifyListeners();
  }

  void setSide(String side) {
    selectedSide = side;
    notifyListeners();
  }

  Future<void> createPreview({required double volume, required double sl, required double tp, int deviation = 20}) async {
    if (_token.isEmpty) throw Exception('Isi token MT5 di Setup terlebih dahulu.');
    final idempotencyKey = '${DateTime.now().microsecondsSinceEpoch}-${selectedSymbol.toLowerCase()}';
    preview = await api.previewOrder(
      token: _token,
      symbol: selectedSymbol,
      side: selectedSide,
      volume: volume,
      sl: sl,
      tp: tp,
      deviation: deviation,
      idempotencyKey: idempotencyKey,
    );
    notifyListeners();
  }

  Future<Map<String, dynamic>> confirmPreview() async {
    final current = preview;
    if (current == null) throw Exception('Belum ada order preview.');
    final result = await api.confirmOrder(token: _token, preview: current);
    preview = null;
    await refresh();
    notifyListeners();
    return result;
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

class ForexApi {
  ForexApi(String baseUrl) : baseUri = Uri.parse(baseUrl.replaceFirst(RegExp(r'/$'), ''));
  final Uri baseUri;

  Map<String, String> _headers(String token) => {
        'Accept': 'application/json',
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $token',
      };

  Future<dynamic> _get(String path, String token) async {
    final response = await http.get(baseUri.resolve(path), headers: _headers(token)).timeout(const Duration(seconds: 8));
    return _decode(response);
  }

  Future<dynamic> _post(String path, String token, Map<String, dynamic> body) async {
    final response = await http
        .post(baseUri.resolve(path), headers: _headers(token), body: jsonEncode(body))
        .timeout(const Duration(seconds: 10));
    return _decode(response);
  }

  dynamic _decode(http.Response response) {
    dynamic body;
    try {
      body = jsonDecode(response.body);
    } catch (_) {
      body = response.body;
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final detail = body is Map ? body['detail'] : body;
      throw Exception(detail?.toString() ?? 'Backend HTTP ${response.statusCode}');
    }
    return body;
  }

  Future<List<ForexQuote>> getQuotes({required List<String> symbols, required String token}) async {
    final data = await _get('/api/v1/quotes?symbols=${Uri.encodeQueryComponent(symbols.join(','))}', token);
    return ((data['quotes'] as List<dynamic>?) ?? []).map((item) => ForexQuote.fromJson(item as Map<String, dynamic>)).toList();
  }

  Future<AccountSnapshot> getAccount({required String token}) async {
    return AccountSnapshot.fromJson(await _get('/api/v1/account', token) as Map<String, dynamic>);
  }

  Future<List<ForexPosition>> getPositions({required String token}) async {
    final data = await _get('/api/v1/positions', token) as Map<String, dynamic>;
    return ((data['positions'] as List<dynamic>?) ?? []).map((item) => ForexPosition.fromJson(item as Map<String, dynamic>)).toList();
  }

  Future<OrderPreview> previewOrder({required String token, required String symbol, required String side, required double volume, required double sl, required double tp, required int deviation, required String idempotencyKey}) async {
    final data = await _post('/api/v1/orders/preview', token, {
      'symbol': symbol,
      'side': side,
      'volume': volume,
      'sl': sl,
      'tp': tp,
      'deviation': deviation,
      'idempotency_key': idempotencyKey,
    });
    return OrderPreview.fromJson(data as Map<String, dynamic>);
  }

  Future<Map<String, dynamic>> confirmOrder({required String token, required OrderPreview preview}) async {
    return await _post('/api/v1/orders/confirm', token, preview.toJson()) as Map<String, dynamic>;
  }
}

class ForexQuote {
  const ForexQuote({required this.symbol, required this.bid, required this.ask, required this.spreadPips, required this.time});
  final String symbol;
  final double bid;
  final double ask;
  final double spreadPips;
  final DateTime time;
  double get mid => (bid + ask) / 2;

  factory ForexQuote.fromJson(Map<String, dynamic> json) => ForexQuote(
        symbol: json['symbol'] as String,
        bid: (json['bid'] as num).toDouble(),
        ask: (json['ask'] as num).toDouble(),
        spreadPips: (json['spread_pips'] as num).toDouble(),
        time: DateTime.tryParse(json['time'] as String? ?? '')?.toLocal() ?? DateTime.now(),
      );
}

class AccountSnapshot {
  const AccountSnapshot({required this.login, required this.server, required this.currency, required this.balance, required this.equity, required this.marginFree, required this.mode});
  final int login;
  final String server;
  final String currency;
  final double balance;
  final double equity;
  final double marginFree;
  final String mode;

  factory AccountSnapshot.fromJson(Map<String, dynamic> json) => AccountSnapshot(
        login: (json['login'] as num).toInt(),
        server: json['server'] as String? ?? '-',
        currency: json['currency'] as String? ?? '-',
        balance: (json['balance'] as num).toDouble(),
        equity: (json['equity'] as num).toDouble(),
        marginFree: (json['margin_free'] as num).toDouble(),
        mode: json['mode'] as String? ?? 'demo',
      );
}

class ForexPosition {
  const ForexPosition({required this.ticket, required this.symbol, required this.side, required this.volume, required this.priceOpen, required this.sl, required this.tp, required this.profit});
  final int ticket;
  final String symbol;
  final String side;
  final double volume;
  final double priceOpen;
  final double sl;
  final double tp;
  final double profit;

  factory ForexPosition.fromJson(Map<String, dynamic> json) => ForexPosition(
        ticket: (json['ticket'] as num).toInt(),
        symbol: json['symbol'] as String,
        side: json['side'] as String,
        volume: (json['volume'] as num).toDouble(),
        priceOpen: (json['price_open'] as num).toDouble(),
        sl: (json['sl'] as num?)?.toDouble() ?? 0,
        tp: (json['tp'] as num?)?.toDouble() ?? 0,
        profit: (json['profit'] as num?)?.toDouble() ?? 0,
      );
}

class OrderPreview {
  const OrderPreview({required this.intentHash, required this.idempotencyKey, required this.symbol, required this.side, required this.volume, required this.entry, required this.sl, required this.tp, required this.estimatedLoss, required this.estimatedMargin, required this.expiresAt, required this.mode});
  final String intentHash;
  final String idempotencyKey;
  final String symbol;
  final String side;
  final double volume;
  final double entry;
  final double sl;
  final double tp;
  final double estimatedLoss;
  final double estimatedMargin;
  final String expiresAt;
  final String mode;

  factory OrderPreview.fromJson(Map<String, dynamic> json) => OrderPreview(
        intentHash: json['intent_hash'] as String,
        idempotencyKey: json['idempotency_key'] as String,
        symbol: json['symbol'] as String,
        side: json['side'] as String,
        volume: (json['volume'] as num).toDouble(),
        entry: (json['entry'] as num).toDouble(),
        sl: (json['sl'] as num).toDouble(),
        tp: (json['tp'] as num).toDouble(),
        estimatedLoss: (json['estimated_loss'] as num).toDouble(),
        estimatedMargin: (json['estimated_margin'] as num).toDouble(),
        expiresAt: json['expires_at'] as String,
        mode: json['mode'] as String? ?? 'demo',
      );

  Map<String, dynamic> toJson() => {
        'intent_hash': intentHash,
        'idempotency_key': idempotencyKey,
        'symbol': symbol,
        'side': side,
        'volume': volume,
        'entry': entry,
        'sl': sl,
        'tp': tp,
        'estimated_loss': estimatedLoss,
        'estimated_margin': estimatedMargin,
        'expires_at': expiresAt,
        'mode': mode,
      };
}

class OverviewPage extends StatelessWidget {
  const OverviewPage({required this.state, super.key});
  final ForexState state;

  @override
  Widget build(BuildContext context) {
    return PagePadding(
      child: ListenableBuilder(
        listenable: state,
        builder: (context, _) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Forex live desk', style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
          const Text('Harga bid/ask dari terminal MT5'),
          const SizedBox(height: 12),
          if (state.error != null) Notice(text: state.error!, danger: true),
          if (state.token.isEmpty) const Notice(text: 'Belum terhubung. Masukkan token bridge di Setup.', danger: true),
          if (state.account != null) AccountCard(account: state.account!),
          const SizedBox(height: 16),
          const SectionTitle('Watchlist forex'),
          const SizedBox(height: 8),
          ...state.symbols.map((symbol) {
            final quote = state.quotes[symbol];
            return QuoteTile(quote: quote, symbol: symbol, onTap: () => state.selectSymbol(symbol));
          }),
          const SizedBox(height: 12),
          const Notice(text: 'Quote live bukan jaminan harga eksekusi. Server memvalidasi quote, spread, margin, SL, dan TP lagi sebelum order.'),
        ]),
      ),
    );
  }
}

class MarketsPage extends StatelessWidget {
  const MarketsPage({required this.state, super.key});
  final ForexState state;

  @override
  Widget build(BuildContext context) {
    return PagePadding(
      child: ListenableBuilder(
        listenable: state,
        builder: (context, _) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Market', style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
          const Text('Broker symbols dapat memiliki suffix seperti EURUSDm atau EURUSD.a.'),
          const SizedBox(height: 16),
          ...state.symbols.map((symbol) => QuoteTile(quote: state.quotes[symbol], symbol: symbol, onTap: () => state.selectSymbol(symbol))),
          const SizedBox(height: 12),
          if (state.account != null) Text('Server: ${state.account!.server} · Account: ${state.account!.login}'),
        ]),
      ),
    );
  }
}

class PlanPage extends StatefulWidget {
  const PlanPage({required this.state, super.key});
  final ForexState state;

  @override
  State<PlanPage> createState() => _PlanPageState();
}

class _PlanPageState extends State<PlanPage> {
  final volumeController = TextEditingController(text: '0.10');
  final slController = TextEditingController();
  final tpController = TextEditingController();
  final deviationController = TextEditingController(text: '20');
  bool submitting = false;

  @override
  void dispose() {
    volumeController.dispose();
    slController.dispose();
    tpController.dispose();
    deviationController.dispose();
    super.dispose();
  }

  void useQuoteLevels() {
    final quote = widget.state.quotes[widget.state.selectedSymbol];
    if (quote == null) return;
    final digits = quote.symbol == 'USDJPY' ? 3 : 5;
    final step = quote.symbol == 'USDJPY' ? 0.100 : 0.00100;
    final entry = widget.state.selectedSide == 'buy' ? quote.ask : quote.bid;
    final sl = widget.state.selectedSide == 'buy' ? entry - step * 10 : entry + step * 10;
    final tp = widget.state.selectedSide == 'buy' ? entry + step * 20 : entry - step * 20;
    slController.text = sl.toStringAsFixed(digits);
    tpController.text = tp.toStringAsFixed(digits);
    setState(() {});
  }

  Future<void> preview() async {
    final volume = double.tryParse(volumeController.text);
    final sl = double.tryParse(slController.text);
    final tp = double.tryParse(tpController.text);
    final deviation = int.tryParse(deviationController.text) ?? 20;
    if (volume == null || sl == null || tp == null || volume <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Volume, SL, dan TP wajib diisi.')));
      return;
    }
    setState(() => submitting = true);
    try {
      await widget.state.createPreview(volume: volume, sl: sl, tp: tp, deviation: deviation);
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Preview lolos validasi awal server. Buka Orders untuk konfirmasi.')));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))));
    } finally {
      if (mounted) setState(() => submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    return PagePadding(
      child: ListenableBuilder(
        listenable: state,
        builder: (context, _) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Trade plan', style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
          const Text('Forex long/short plan dengan SL dan TP wajib.'),
          const SizedBox(height: 16),
          DropdownButtonFormField<String>(
            value: state.selectedSymbol,
            decoration: const InputDecoration(labelText: 'Symbol broker', border: OutlineInputBorder()),
            items: state.symbols.map((symbol) => DropdownMenuItem(value: symbol, child: Text(symbol))).toList(),
            onChanged: (value) {
              if (value != null) state.selectSymbol(value);
            },
          ),
          const SizedBox(height: 12),
          SegmentedButton<String>(
            segments: const [ButtonSegment(value: 'buy', label: Text('BUY'), icon: Icon(Icons.arrow_upward)), ButtonSegment(value: 'sell', label: Text('SELL'), icon: Icon(Icons.arrow_downward))],
            selected: {state.selectedSide},
            onSelectionChanged: (selected) => state.setSide(selected.first),
          ),
          const SizedBox(height: 12),
          Row(children: [Expanded(child: NumberField(label: 'Volume (lot)', controller: volumeController)), const SizedBox(width: 8), Expanded(child: NumberField(label: 'Max deviation', controller: deviationController))]),
          const SizedBox(height: 12),
          Row(children: [Expanded(child: NumberField(label: 'Stop loss', controller: slController)), const SizedBox(width: 8), Expanded(child: NumberField(label: 'Take profit', controller: tpController))]),
          const SizedBox(height: 8),
          TextButton.icon(onPressed: useQuoteLevels, icon: const Icon(Icons.auto_fix_high), label: const Text('Isi level dari quote')),
          const SizedBox(height: 8),
          FilledButton.icon(onPressed: submitting ? null : preview, icon: const Icon(Icons.verified_outlined), label: Text(submitting ? 'Memvalidasi...' : 'Preview & risk check')),
          const SizedBox(height: 16),
          if (state.preview != null) PreviewCard(preview: state.preview!),
          const SizedBox(height: 12),
          const Notice(text: 'Risk dihitung server memakai contract size, tick value, margin, conversion, spread, dan aturan symbol broker. Estimasi loss bukan jaminan loss maksimum.'),
        ]),
      ),
    );
  }
}

class OrdersPage extends StatelessWidget {
  const OrdersPage({required this.state, super.key});
  final ForexState state;

  @override
  Widget build(BuildContext context) {
    return PagePadding(
      child: ListenableBuilder(
        listenable: state,
        builder: (context, _) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Orders & positions', style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
          const Text('Order tidak pernah dikirim tanpa konfirmasi ticket ini.'),
          const SizedBox(height: 16),
          if (state.preview != null) ...[
            PreviewCard(preview: state.preview!),
            const SizedBox(height: 8),
            FilledButton.icon(onPressed: () => _confirm(context), icon: const Icon(Icons.send), label: const Text('Konfirmasi & kirim ke MT5')),
            const SizedBox(height: 16),
          ],
          const SectionTitle('Open positions'),
          const SizedBox(height: 8),
          if (state.positions.isEmpty) const Text('Tidak ada posisi terbuka.'),
          ...state.positions.map((position) => PositionTile(position: position)),
        ]),
      ),
    );
  }

  Future<void> _confirm(BuildContext context) async {
    final preview = state.preview;
    if (preview == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Konfirmasi order MT5'),
        content: Text('Kirim ${preview.side.toUpperCase()} ${preview.volume} ${preview.symbol}\nEntry sekitar ${preview.entry}\nSL ${preview.sl}\nTP ${preview.tp}\nEstimasi loss ${preview.estimatedLoss.toStringAsFixed(2)}?\n\nMode: ${preview.mode}'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Batal')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Saya setuju')),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    try {
      final result = await state.confirmPreview();
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('MT5 result: ${result['status'] ?? result['retcode'] ?? 'submitted'}')));
    } catch (e) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))));
    }
  }
}

class SettingsPage extends StatefulWidget {
  const SettingsPage({required this.state, super.key});
  final ForexState state;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late final TextEditingController tokenController;
  bool saving = false;

  @override
  void initState() {
    super.initState();
    tokenController = TextEditingController(text: widget.state.token);
  }

  @override
  void dispose() {
    tokenController.dispose();
    super.dispose();
  }

  Future<void> save() async {
    setState(() => saving = true);
    await widget.state.setToken(tokenController.text);
    if (mounted) setState(() => saving = false);
  }

  @override
  Widget build(BuildContext context) {
    return PagePadding(
      child: ListenableBuilder(
        listenable: widget.state,
        builder: (context, _) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Connection setup', style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
          const Text('Token disimpan memakai Android Keystore. Password MT5 tetap di server.'),
          const SizedBox(height: 16),
          Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Backend URL', style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 4),
            SelectableText(apiBaseUrl),
            const SizedBox(height: 12),
            TextField(controller: tokenController, obscureText: true, decoration: const InputDecoration(labelText: 'Bridge API token', border: OutlineInputBorder())),
            const SizedBox(height: 10),
            FilledButton(onPressed: saving ? null : save, child: Text(saving ? 'Menyimpan...' : 'Simpan & connect')),
          ]))),
          const SizedBox(height: 16),
          const Notice(text: 'Untuk build release, set API_BASE_URL ke endpoint HTTPS milikmu. Jangan expose port MT5 mentah ke internet. Gunakan VPN/private network atau reverse proxy HTTPS.'),
          const SizedBox(height: 12),
          const SectionTitle('Mode aman'),
          const SizedBox(height: 8),
          const Text('Server default demo. Live trading hanya aktif jika backend mengizinkan account allowlist, LIVE_TRADING_ENABLED=true, dan risk gate lulus.'),
        ]),
      ),
    );
  }
}

class AccountCard extends StatelessWidget {
  const AccountCard({required this.account, super.key});
  final AccountSnapshot account;

  @override
  Widget build(BuildContext context) => Card(color: const Color(0xffeef4ff), child: Padding(padding: const EdgeInsets.all(16), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [Text('MT5 ${account.mode.toUpperCase()}', style: const TextStyle(fontWeight: FontWeight.bold)), Text('${account.login} · ${account.server}')]),
        const SizedBox(height: 12),
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [Metric(label: 'Balance', value: '${account.currency} ${account.balance.toStringAsFixed(2)}'), Metric(label: 'Equity', value: '${account.currency} ${account.equity.toStringAsFixed(2)}'), Metric(label: 'Free margin', value: '${account.currency} ${account.marginFree.toStringAsFixed(2)}')]),
      ])));
}

class PreviewCard extends StatelessWidget {
  const PreviewCard({required this.preview, super.key});
  final OrderPreview preview;

  @override
  Widget build(BuildContext context) => Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [Text('${preview.side.toUpperCase()} ${preview.symbol}', style: const TextStyle(fontWeight: FontWeight.bold)), Chip(label: Text(preview.mode.toUpperCase()))]),
        const SizedBox(height: 8),
        Text('Volume ${preview.volume} lot · Entry ${preview.entry}'),
        Text('SL ${preview.sl} · TP ${preview.tp}'),
        Text('Estimated loss ${preview.estimatedLoss.toStringAsFixed(2)} · Margin ${preview.estimatedMargin.toStringAsFixed(2)}'),
        Text('Expires ${DateFormat('HH:mm:ss').format(DateTime.parse(preview.expiresAt).toLocal())}'),
      ])));
}

class PositionTile extends StatelessWidget {
  const PositionTile({required this.position, super.key});
  final ForexPosition position;

  @override
  Widget build(BuildContext context) => Card(margin: const EdgeInsets.only(bottom: 8), child: ListTile(title: Text('${position.side.toUpperCase()} ${position.symbol}'), subtitle: Text('${position.volume} lot · Open ${position.priceOpen} · SL ${position.sl} · TP ${position.tp}'), trailing: Text(position.profit.toStringAsFixed(2), style: TextStyle(color: position.profit >= 0 ? Colors.green : Colors.red, fontWeight: FontWeight.bold))));
}

class QuoteTile extends StatelessWidget {
  const QuoteTile({required this.quote, required this.symbol, required this.onTap, super.key});
  final ForexQuote? quote;
  final String symbol;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Card(margin: const EdgeInsets.only(bottom: 8), child: ListTile(onTap: onTap, title: Text(symbol, style: const TextStyle(fontWeight: FontWeight.bold)), subtitle: Text(quote == null ? 'Menunggu tick...' : 'Spread ${quote!.spreadPips.toStringAsFixed(1)} pips · ${DateFormat('HH:mm:ss').format(quote!.time)}'), trailing: quote == null ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)) : Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [Text('B ${quote!.bid}', style: const TextStyle(fontSize: 12)), Text('A ${quote!.ask}', style: const TextStyle(fontWeight: FontWeight.bold))])));
}

class ConnectionBadge extends StatelessWidget {
  const ConnectionBadge({required this.connected, super.key});
  final bool connected;
  @override
  Widget build(BuildContext context) => Chip(avatar: Icon(connected ? Icons.circle : Icons.circle_outlined, color: connected ? Colors.green : Colors.red, size: 14), label: Text(connected ? 'LIVE' : 'OFFLINE'));
}

class Metric extends StatelessWidget {
  const Metric({required this.label, required this.value, super.key});
  final String label;
  final String value;
  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(label, style: const TextStyle(fontSize: 11)), Text(value, style: const TextStyle(fontWeight: FontWeight.bold))]);
}

class PagePadding extends StatelessWidget {
  const PagePadding({required this.child, super.key});
  final Widget child;
  @override
  Widget build(BuildContext context) => SingleChildScrollView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), child: child);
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

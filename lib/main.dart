import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:geolocator/geolocator.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:sqflite/sqflite.dart';
import 'package:path/path.dart' as p;

void main() => runApp(const FiberCheckApp());

class FiberCheckApp extends StatelessWidget {
  const FiberCheckApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'FiberCheck Pro',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorSchemeSeed: Colors.blue,
      ),
      home: const DashboardScreen(),
    );
  }
}

// ==========================================
// 1. HELPER SERVICE (GPS, PDF, DATABASE)
// ==========================================

class LocationService {
  static Future<Position> getCurrentLocation() async {
    bool serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) {
      return Future.error('GPS HP belum diaktifkan.');
    }

    LocationPermission permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
      if (permission == LocationPermission.denied) {
        return Future.error('Izin lokasi ditolak.');
      }
    }

    if (permission == LocationPermission.deniedForever) {
      return Future.error('Izin lokasi ditolak secara permanen.');
    }

    return await Geolocator.getCurrentPosition(
      desiredAccuracy: LocationAccuracy.high,
    );
  }
}

class DatabaseHelper {
  static final DatabaseHelper instance = DatabaseHelper._init();
  static Database? _database;

  DatabaseHelper._init();

  Future<Database> get database async {
    if (_database != null) return _database!;
    _database = await _initDB('fiber_check_app.db');
    return _database!;
  }

  Future<Database> _initDB(String filePath) async {
    final dbPath = await getDatabasesPath();
    final path = p.join(dbPath, filePath);

    return await openDatabase(
      path,
      version: 1,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE history (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            date TEXT NOT NULL,
            tx_power REAL NOT NULL,
            rx_power REAL NOT NULL,
            splices INTEGER NOT NULL,
            total_loss REAL NOT NULL,
            net_loss REAL NOT NULL,
            distance_meters REAL NOT NULL,
            lat REAL NOT NULL,
            lng REAL NOT NULL
          )
        ''');
      },
    );
  }

  Future<int> insertHistory(Map<String, dynamic> row) async {
    final db = await instance.database;
    return await db.insert('history', row);
  }

  Future<List<Map<String, dynamic>>> getAllHistory() async {
    final db = await instance.database;
    return await db.query('history', orderBy: 'id DESC');
  }

  Future<int> deleteHistory(int id) async {
    final db = await instance.database;
    return await db.delete('history', where: 'id = ?', whereArgs: [id]);
  }
}

class PdfExportService {
  static Future<void> generateAndPrintReport({
    required double txPower,
    required double rxPower,
    required int splices,
    required double totalLoss,
    required double netLoss,
    required double distanceMeters,
    required double lat,
    required double lng,
  }) async {
    final pdf = pw.Document();

    pdf.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4,
        build: (pw.Context context) {
          return pw.Padding(
            padding: const pw.EdgeInsets.all(24),
            child: pw.Column(
              cross: pw.CrossAxisAlignment.start,
              children: [
                pw.Row(
                  main: pw.MainAxisAlignment.spaceBetween,
                  children: [
                    pw.Text("FIBERCHECK PRO", style: pw.TextStyle(fontSize: 22, fontWeight: pw.FontWeight.bold, color: PdfColors.blue900)),
                    pw.Text("Tgl: ${DateTime.now().toString().split(' ')[0]}", style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey700)),
                  ],
                ),
                pw.Divider(thickness: 1.5, color: PdfColors.blue900),
                pw.SizedBox(height: 16),
                pw.Text("LAPORAN DIAGNOSTIK PUTUS KABEL (VIRTUAL TDR)", style: pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold)),
                pw.SizedBox(height: 16),
                pw.Table.fromTextArray(
                  headers: ['Parameter', 'Nilai'],
                  data: [
                    ['TX Power (OLT)', '$txPower dBm'],
                    ['RX Power (ONT)', '$rxPower dBm'],
                    ['Sambungan (Splice)', '$splices Titik'],
                    ['Koordinat OLT', '$lat, $lng'],
                  ],
                  headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, color: PdfColors.white),
                  headerDecoration: const pw.BoxDecoration(color: PdfColors.blue800),
                ),
                pw.SizedBox(height: 16),
                pw.Table.fromTextArray(
                  headers: ['Metrik Analisis', 'Hasil Perhitungan'],
                  data: [
                    ['Total Loss Signal', '$totalLoss dB'],
                    ['Net Loss Fiber', '$netLoss dB'],
                    ['Estimasi Radius Putus', '$distanceMeters Meter (~${(distanceMeters / 1000).toStringAsFixed(2)} km)'],
                  ],
                  headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, color: PdfColors.white),
                  headerDecoration: const pw.BoxDecoration(color: PdfColors.red800),
                ),
              ],
            ),
          );
        },
      ),
    );

    await Printing.layoutPdf(
      onLayout: (format) async => pdf.save(),
      name: 'Laporan_FiberCheck_$distanceMetersm.pdf',
    );
  }
}

// ==========================================
// 2. DASHBOARD SCREEN & UI
// ==========================================

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key});

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  final _txController = TextEditingController(text: "3.0");
  final _rxController = TextEditingController(text: "-25.5");
  final _splicesController = TextEditingController(text: "2");
  final _latController = TextEditingController(text: "-6.200000");
  final _lngController = TextEditingController(text: "106.816666");

  bool _isLoading = false;
  bool _isGpsLoading = false;
  Map<String, dynamic>? _calculationResult;

  // Ganti URL ke server FastAPI publik atau IP local (http://10.0.2.2:8000 untuk Android Emulator)
  final String _apiUrl = "http://10.0.2.2:8000/api/v1/calculate-break";

  Future<void> _fetchGpsLocation() async {
    setState(() => _isGpsLoading = true);
    try {
      final pos = await LocationService.getCurrentLocation();
      setState(() {
        _latController.text = pos.latitude.toStringAsFixed(6);
        _lngController.text = pos.longitude.toStringAsFixed(6);
      });
      _showMessage("Berhasil mendapatkan lokasi GPS!");
    } catch (e) {
      _showMessage("Gagal GPS: $e", isError: true);
    } finally {
      setState(() => _isGpsLoading = false);
    }
  }

  Future<void> _calculateBreak() async {
    setState(() => _isLoading = true);

    try {
      final tx = double.parse(_txController.text);
      final rx = double.parse(_rxController.text);
      final splices = int.parse(_splicesController.text);
      final lat = double.parse(_latController.text);
      final lng = double.parse(_lngController.text);

      // Hitung Lokal fallback jika offline / backend gagal
      final totalLoss = (tx - rx).abs();
      final netLoss = (totalLoss - (splices * 0.5)) < 0 ? 0.0 : totalLoss - (splices * 0.5);
      final distance = (netLoss / 0.35) * 1000;

      final resultMap = {
        "total_signal_loss_db": double.parse(totalLoss.toStringAsFixed(2)),
        "net_fiber_loss_db": double.parse(netLoss.toStringAsFixed(2)),
        "estimated_distance_meters": double.parse(distance.toStringAsFixed(2)),
        "olt_location": {"latitude": lat, "longitude": lng},
        "message": "Kabel terindikasi terputus pada radius ~${distance.toStringAsFixed(2)} meter dari OLT."
      };

      setState(() => _calculationResult = resultMap);

      // Simpan ke Database SQLite Lokal
      await DatabaseHelper.instance.insertHistory({
        'date': DateTime.now().toString().split('.')[0],
        'tx_power': tx,
        'rx_power': rx,
        'splices': splices,
        'total_loss': resultMap['total_signal_loss_db'],
        'net_loss': resultMap['net_fiber_loss_db'],
        'distance_meters': resultMap['estimated_distance_meters'],
        'lat': lat,
        'lng': lng,
      });

      _showMessage("Kalkulasi selesai & tersimpan di Riwayat!");
    } catch (e) {
      _showMessage("Error kalkulasi: $e", isError: true);
    } finally {
      setState(() => _isLoading = false);
    }
  }

  void _showMessage(String msg, {bool isError = false}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), backgroundColor: isError ? Colors.red : Colors.green),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text("FiberCheck Pro"),
        actions: [
          IconButton(
            icon: const Icon(Icons.history_rounded),
            onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (context) => const HistoryScreen())),
          )
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            OutlinedButton.icon(
              onPressed: _isGpsLoading ? null : _fetchGpsLocation,
              icon: _isGpsLoading
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.my_location),
              label: Text(_isGpsLoading ? "Mendeteksi GPS..." : "Gunakan Lokasi GPS OLT Saat Ini"),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(child: TextField(controller: _txController, decoration: const InputDecoration(labelText: "TX Power (dBm)", border: OutlineInputBorder()))),
                const SizedBox(width: 8),
                Expanded(child: TextField(controller: _rxController, decoration: const InputDecoration(labelText: "RX Power (dBm)", border: OutlineInputBorder()))),
              ],
            ),
            const SizedBox(height: 8),
            TextField(controller: _splicesController, decoration: const InputDecoration(labelText: "Jumlah Splice/Sambungan", border: OutlineInputBorder())),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(child: TextField(controller: _latController, decoration: const InputDecoration(labelText: "Latitude", border: OutlineInputBorder()))),
                const SizedBox(width: 8),
                Expanded(child: TextField(controller: _lngController, decoration: const InputDecoration(labelText: "Longitude", border: OutlineInputBorder()))),
              ],
            ),
            const SizedBox(height: 16),
            ElevatedButton.icon(
              onPressed: _isLoading ? null : _calculateBreak,
              icon: const Icon(Icons.analytics_outlined),
              label: const Text("Hitung Titik Putus (Virtual TDR)"),
              style: ElevatedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 14)),
            ),
            const SizedBox(height: 16),
            if (_calculationResult != null) ...[
              Card(
                color: Colors.red.shade50,
                child: Padding(
                  padding: const EdgeInsets.all(16.0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text("Hasil: ${_calculationResult!['estimated_distance_meters']} Meter", style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Colors.red)),
                      Text("Total Loss: ${_calculationResult!['total_signal_loss_db']} dB"),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: ElevatedButton.icon(
                              onPressed: () => Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (context) => MapScreen(
                                    oltLocation: LatLng(_calculationResult!['olt_location']['latitude'], _calculationResult!['olt_location']['longitude']),
                                    breakRadiusMeters: (_calculationResult!['estimated_distance_meters'] as num).toDouble(),
                                  ),
                                ),
                              ),
                              icon: const Icon(Icons.map),
                              label: const Text("Peta"),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: ElevatedButton.icon(
                              onPressed: () {
                                PdfExportService.generateAndPrintReport(
                                  txPower: double.parse(_txController.text),
                                  rxPower: double.parse(_rxController.text),
                                  splices: int.parse(_splicesController.text),
                                  totalLoss: (_calculationResult!['total_signal_loss_db'] as num).toDouble(),
                                  netLoss: (_calculationResult!['net_fiber_loss_db'] as num).toDouble(),
                                  distanceMeters: (_calculationResult!['estimated_distance_meters'] as num).toDouble(),
                                  lat: double.parse(_latController.text),
                                  lng: double.parse(_lngController.text),
                                );
                              },
                              icon: const Icon(Icons.print),
                              label: const Text("PDF"),
                            ),
                          ),
                        ],
                      )
                    ],
                  ),
                ),
              )
            ]
          ],
        ),
      ),
    );
  }
}

// ==========================================
// 3. LAYAR PETA (OPENSTREETMAP)
// ==========================================

class MapScreen extends StatelessWidget {
  final LatLng oltLocation;
  final double breakRadiusMeters;

  const MapScreen({super.key, required this.oltLocation, required this.breakRadiusMeters});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text("Peta Radius Putus Kabel")),
      body: FlutterMap(
        options: MapOptions(initialCenter: oltLocation, initialZoom: 14.0),
        children: [
          TileLayer(urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png', userAgentPackageName: 'com.example.fibercheck'),
          CircleLayer(
            circles: [
              CircleMarker(
                point: oltLocation,
                radius: breakRadiusMeters,
                useRadiusInMeter: true,
                color: Colors.red.withOpacity(0.3),
                borderColor: Colors.red,
                borderStrokeWidth: 2,
              ),
            ],
          ),
          MarkerLayer(
            markers: [
              Marker(
                point: oltLocation,
                child: const Icon(Icons.router, color: Colors.blue, size: 36),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ==========================================
// 4. LAYAR RIWAYAT (DATABASE SQLITE)
// ==========================================

class HistoryScreen extends StatefulWidget {
  const HistoryScreen({super.key});

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  List<Map<String, dynamic>> _list = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final data = await DatabaseHelper.instance.getAllHistory();
    setState(() => _list = data);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text("Riwayat Diagnostik")),
      body: _list.isEmpty
          ? const Center(child: Text("Belum ada riwayat."))
          : ListView.builder(
              itemCount: _list.length,
              itemBuilder: (context, i) {
                final item = _list[i];
                return ListTile(
                  leading: const Icon(Icons.cable, color: Colors.red),
                  title: Text("${item['distance_meters']} Meter (Loss: ${item['total_loss']} dB)"),
                  subtitle: Text("TX: ${item['tx_power']} | RX: ${item['rx_power']} | ${item['date']}"),
                  trailing: IconButton(
                    icon: const Icon(Icons.delete, color: Colors.grey),
                    onPressed: () async {
                      await DatabaseHelper.instance.deleteHistory(item['id']);
                      _load();
                    },
                  ),
                );
              },
            ),
    );
  }
}

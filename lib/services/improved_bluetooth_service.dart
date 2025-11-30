import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:permission_handler/permission_handler.dart';
import 'package:konvo/models/nearby_user.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

class ImprovedBluetoothDiscoveryService {
final FlutterBluePlus _flutterBlue = FlutterBluePlus();
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  final FirebaseAuth _auth = FirebaseAuth.instance;

  final List<NearbyUser> _nearbyUsers = [];
  final StreamController<List<NearbyUser>> _nearbyUsersController =
      StreamController<List<NearbyUser>>.broadcast();

  Stream<List<NearbyUser>> get nearbyUsersStream =>
      _nearbyUsersController.stream;

  // Call this whenever you update _nearbyUsers
  void _emitUsersUpdate() {
    _nearbyUsersController.add(List.from(_nearbyUsers));
  }

  double getApproximateDistance(int rssi) {
    const int txPower = -59;
    if (rssi == 0) return -1.0;

    double ratio = rssi * 1.0 / txPower;

    if (ratio < 1.0) {
      return pow(ratio, 10).toDouble();
    } else {
      return (0.89976 * pow(ratio, 7.7095) + 0.111).toDouble();
    }
  }

  String getSignalStrength(int rssi) {
    if (rssi > -50) return "Excellent";
    if (rssi > -60) return "Très bon";
    if (rssi > -70) return "Bon";
    if (rssi > -80) return "Moyen";
    return "Faible";
  }
  

  StreamSubscription<List<ScanResult>>? _scanSubscription;
  StreamSubscription? _advertisingSubscription;

  Timer? _discoverTimer;
  Timer? _advertiseTimer;
  String? _currentSessionId;

  bool _isDiscovering = false;
  bool _isAdvertising = false;

  // ---------------------------------------------------------------------------
  // START DISCOVERY
  // ---------------------------------------------------------------------------
  Future<void> startDiscovery() async {
  if (_isDiscovering) return;

  // 🔥 DEMANDE PERMISSIONS AVANT TOUT
  bool ok = await _checkPermissions();
  if (!ok) {
    print("[Bluetooth] Permissions refusées !");
    return;
  }

  _isDiscovering = true;
  print("[Bluetooth] Starting discovery...");


    await FlutterBluePlus.startScan(
      timeout: const Duration(seconds: 5),
      androidUsesFineLocation: true,
    );

    // Listen to scan events
    _scanSubscription = FlutterBluePlus.scanResults.listen(
      (results) async {
        for (var r in results) {
          final String deviceId = r.device.remoteId.str;
          final int rssi = r.rssi;
          await _advertiseRSSI(deviceId, rssi);
        }
      },
    );

    startDiscoveryTimer();
  }

  // ---------------------------------------------------------------------------
  // STOP DISCOVERY
  // ---------------------------------------------------------------------------
  Future<void> stopDiscovery() async {
    if (!_isDiscovering) return;

    print("[Bluetooth] Stopping discovery...");
    _isDiscovering = false;

    try {
      await FlutterBluePlus.stopScan();
    } catch (_) {}

    await _scanSubscription?.cancel();
    _scanSubscription = null;

    stopDiscoveryTimer();

    // Mark session inactive
    final user = _auth.currentUser;
    if (user != null && _currentSessionId != null) {
      await _firestore.collection('bluetooth_sessions').doc(_currentSessionId).update({
        "isActive": false,
      }).catchError((_) {});
    }

    _currentSessionId = null;
  }

  // ---------------------------------------------------------------------------
  // DISCOVERY TIMER LOOP
  // ---------------------------------------------------------------------------
  void startDiscoveryTimer() {
    _discoverTimer?.cancel();
    _discoverTimer = Timer.periodic(const Duration(seconds: 8), (_) async {
      print("[Bluetooth] Refreshing discovery...");
      await FlutterBluePlus.stopScan().catchError((_) {});
      await FlutterBluePlus.startScan(
        timeout: const Duration(seconds: 5),
        androidUsesFineLocation: true,
      );
    });
  }

  void stopDiscoveryTimer() {
    _discoverTimer?.cancel();
    _discoverTimer = null;
  }

  Future<bool> _checkPermissions() async {
  // Bluetooth (Android 12+)
  var bluetoothScan = await Permission.bluetoothScan.request();
  var bluetoothConnect = await Permission.bluetoothConnect.request();
  var bluetoothAdvertise = await Permission.bluetoothAdvertise.request();

  // Localisation (OBLIGATOIRE pour scanner BLE)
  var location = await Permission.locationWhenInUse.request();

  // Micro + stockage si nécessaire
  var mic = await Permission.microphone.request();

  if (bluetoothScan.isGranted &&
      bluetoothConnect.isGranted &&
      bluetoothAdvertise.isGranted &&
      location.isGranted &&
      mic.isGranted) {
    return true;
  }

  print("Permissions manquantes !");
  return false;
}


  // ---------------------------------------------------------------------------
  // ADVERTISE USER INFO (WRITE FIRESTORE)
  // ---------------------------------------------------------------------------
  Future<void> _advertiseUserPresence() async {
    if (_isAdvertising) return;
    _isAdvertising = true;

    print("[Bluetooth] Advertising user presence...");

    final user = _auth.currentUser;
    if (user == null) {
      _isAdvertising = false;
      return;
    }

    // 🔥 KEEP SAME SESSION ID DURING SESSION
    if (_currentSessionId == null) {
      _currentSessionId = _generateSessionId(user.uid);
    }

    final userData = await _fetchUserData(user.uid);

    await _firestore.collection('bluetooth_sessions').doc(_currentSessionId).set({
      'userId': user.uid,
      'userName': userData['name'] ?? '',
      'userEmail': userData['email'] ?? '',
      'profileImage': userData['profileImageBase64'] ?? '',
      'timestamp': FieldValue.serverTimestamp(),
      'isActive': true,
    }, SetOptions(merge: true));

    _isAdvertising = false;
  }

  // ---------------------------------------------------------------------------
  // FETCH USER PROFILE
  // ---------------------------------------------------------------------------
  Future<Map<String, dynamic>> _fetchUserData(String userId) async {
    final snapshot = await _firestore.collection('users').doc(userId).get();
    if (!snapshot.exists) return {};
    return snapshot.data() ?? {};
  }

  // ---------------------------------------------------------------------------
  // ADVERTISE DEVICE RSSI FOR A DISCOVERED DEVICE
  // ---------------------------------------------------------------------------
  Future<void> _advertiseRSSI(String deviceId, int rssi) async {
    final user = _auth.currentUser;
    if (user == null || _currentSessionId == null) return;

    await _firestore
        .collection('bluetooth_sessions')
        .doc(_currentSessionId)
        .collection('detected_devices')
        .doc(deviceId)
        .set({
      'rssi': rssi,
      'lastSeen': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }

  // ---------------------------------------------------------------------------
  // START GLOBAL ADVERTISING LOOP
  // ---------------------------------------------------------------------------
  void startAdvertisingLoop() {
    _advertiseTimer?.cancel();
    _advertiseTimer = Timer.periodic(const Duration(seconds: 10), (_) async {
      await _advertiseUserPresence();
    });
  }

  void stopAdvertisingLoop() {
    _advertiseTimer?.cancel();
    _advertiseTimer = null;
  }

  // ---------------------------------------------------------------------------
  // GENERATE SESSION ID (STABLE)  
  // ---------------------------------------------------------------------------
  String _generateSessionId(String uid) {
    final timestamp = DateTime.now().millisecondsSinceEpoch.toString();
    return base64Url.encode(utf8.encode(uid + timestamp));
  }


  // ---------------------------------------------------------------------------
  // DISPOSE
  // ---------------------------------------------------------------------------
  Future<void> dispose() async {
    await stopDiscovery();
    stopAdvertisingLoop();
  }
}

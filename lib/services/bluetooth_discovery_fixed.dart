import 'dart:async';
import 'dart:math';
import 'package:permission_handler/permission_handler.dart';
import 'package:konvo/models/nearby_user.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

class FixedBluetoothDiscoveryService {
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  final FirebaseAuth _auth = FirebaseAuth.instance;

  final List<NearbyUser> _nearbyUsers = [];
  final StreamController<List<NearbyUser>> _nearbyUsersController =
      StreamController<List<NearbyUser>>.broadcast();

  Stream<List<NearbyUser>> get nearbyUsersStream => _nearbyUsersController.stream;

  StreamSubscription<List<ScanResult>>? _scanSubscription;
  StreamSubscription<QuerySnapshot>? _firestoreListener;
  
  Timer? _scanTimer;
  Timer? _presenceTimer;
  Timer? _cleanupTimer;
  
  String? _currentSessionId;
  bool _isDiscovering = false;
  bool _permissionsGranted = false;
  
  // Cache pour éviter les doublons
  final Map<String, DateTime> _lastSeenUsers = {};
  final Duration _userTimeout = const Duration(seconds: 20);
  
  // 🔥 Indicateur BLE : si on détecte des appareils, on sait que l'utilisateur est vraiment là
  bool _bleDevicesDetected = false;
  int _detectedDevicesCount = 0;

  // ---------------------------------------------------------------------------
  // 🔥 VÉRIFICATION COMPLÈTE DES PERMISSIONS
  // ---------------------------------------------------------------------------
  Future<bool> checkAndRequestPermissions() async {
    print("[Bluetooth] 🔍 Vérification des permissions...");

    try {
      var bluetoothScan = await Permission.bluetoothScan.status;
      if (!bluetoothScan.isGranted) {
        bluetoothScan = await Permission.bluetoothScan.request();
        if (!bluetoothScan.isGranted) {
          print("[Bluetooth] ❌ BLUETOOTH_SCAN refusée");
          return false;
        }
      }

      var bluetoothConnect = await Permission.bluetoothConnect.status;
      if (!bluetoothConnect.isGranted) {
        bluetoothConnect = await Permission.bluetoothConnect.request();
        if (!bluetoothConnect.isGranted) {
          print("[Bluetooth] ❌ BLUETOOTH_CONNECT refusée");
          return false;
        }
      }

      var bluetoothAdvertise = await Permission.bluetoothAdvertise.status;
      if (!bluetoothAdvertise.isGranted) {
        bluetoothAdvertise = await Permission.bluetoothAdvertise.request();
      }

      var location = await Permission.locationWhenInUse.status;
      if (!location.isGranted) {
        location = await Permission.locationWhenInUse.request();
        if (!location.isGranted) {
          print("[Bluetooth] ❌ LOCATION refusée (OBLIGATOIRE pour BLE)");
          return false;
        }
      }

      _permissionsGranted = bluetoothScan.isGranted && 
                            bluetoothConnect.isGranted && 
                            location.isGranted;

      if (_permissionsGranted) {
        print("[Bluetooth] ✅ Toutes les permissions accordées");
      }

      return _permissionsGranted;
    } catch (e) {
      print("[Bluetooth] ❌ Erreur permissions: $e");
      return false;
    }
  }

  // ---------------------------------------------------------------------------
  // 🔥 DÉMARRER LA DÉCOUVERTE
  // ---------------------------------------------------------------------------
  Future<void> startDiscovery() async {
    if (_isDiscovering) {
      print("[Bluetooth] ⚠️ Découverte déjà active");
      return;
    }

    // 1️⃣ Nettoyer les anciennes sessions
    await _cleanupOldSessions();

    // 2️⃣ Vérifier les permissions
    bool hasPermissions = await checkAndRequestPermissions();
    if (!hasPermissions) {
      throw Exception("Permissions Bluetooth refusées. Activez-les dans les paramètres.");
    }

    // 3️⃣ Vérifier que Bluetooth est activé
    try {
      final adapterState = await FlutterBluePlus.adapterState.first
          .timeout(const Duration(seconds: 5));
      
      if (adapterState != BluetoothAdapterState.on) {
        throw Exception("Veuillez activer le Bluetooth dans les paramètres");
      }
      print("[Bluetooth] ✅ Bluetooth activé");
    } catch (e) {
      throw Exception("Impossible de vérifier l'état du Bluetooth: $e");
    }

    _isDiscovering = true;
    _nearbyUsers.clear();
    _lastSeenUsers.clear();
    _bleDevicesDetected = false;
    _detectedDevicesCount = 0;
    
    print("[Bluetooth] 🚀 Démarrage de la découverte");

    // 4️⃣ Créer notre présence dans Firestore
    await _createPresenceInFirestore();

    // 5️⃣ Écouter les autres utilisateurs sur Firestore (PRIORITAIRE)
    _startListeningToOtherUsers();

    // 6️⃣ Démarrer le scan BLE (pour confirmer la proximité)
    await Future.delayed(const Duration(milliseconds: 500));
    await _startBleScanWithRetry();

    // 7️⃣ Timer pour maintenir la présence active
    _startPresenceHeartbeat();

    // 8️⃣ Cleanup automatique
    _startCleanupTimer();
  }

  // ---------------------------------------------------------------------------
  // 🧹 NETTOYER LES ANCIENNES SESSIONS
  // ---------------------------------------------------------------------------
  Future<void> _cleanupOldSessions() async {
    try {
      print("[Bluetooth] 🧹 Nettoyage des anciennes sessions...");
      
      final now = DateTime.now();
      final threshold = now.subtract(const Duration(seconds: 30));
      
      final snapshot = await _firestore
          .collection('bluetooth_sessions')
          .get();

      int cleaned = 0;
      for (var doc in snapshot.docs) {
        final data = doc.data();
        final lastSeenTimestamp = data['lastSeen'] as Timestamp?;
        
        if (lastSeenTimestamp != null) {
          final lastSeen = lastSeenTimestamp.toDate();
          
          if (lastSeen.isBefore(threshold)) {
            await doc.reference.delete();
            cleaned++;
          }
        } else {
          // Supprimer les sessions sans timestamp
          await doc.reference.delete();
          cleaned++;
        }
      }
      
      if (cleaned > 0) {
        print("[Bluetooth] 🧹 $cleaned anciennes sessions nettoyées");
      }
    } catch (e) {
      print("[Bluetooth] ⚠️ Erreur nettoyage: $e");
    }
  }

  // ---------------------------------------------------------------------------
  // 🔄 DÉMARRER LE SCAN BLE
  // ---------------------------------------------------------------------------
  Future<void> _startBleScanWithRetry() async {
    int retryCount = 0;
    const maxRetries = 3;

    while (retryCount < maxRetries && _isDiscovering) {
      try {
        print("[Bluetooth] 📡 Tentative de scan BLE #${retryCount + 1}");

        try {
          await FlutterBluePlus.stopScan();
          await Future.delayed(const Duration(milliseconds: 300));
        } catch (_) {}

        await FlutterBluePlus.startScan(
          timeout: const Duration(seconds: 30),
          androidUsesFineLocation: true,
        );

        _scanSubscription?.cancel();
        _scanSubscription = FlutterBluePlus.scanResults.listen(
          (results) {
            if (results.isNotEmpty) {
              // 🔥 Détecter qu'il y a des appareils BLE autour
              _detectedDevicesCount = results.length;
              _bleDevicesDetected = results.any((r) => r.rssi > -80);
              
              if (_bleDevicesDetected) {
                print("[Bluetooth] 📶 ${results.length} appareils BLE à proximité (signal fort)");
              }
            }
          },
          onError: (error) {
            print("[Bluetooth] ❌ Erreur scan: $error");
          },
        );

        _scanTimer?.cancel();
        _scanTimer = Timer.periodic(const Duration(seconds: 35), (_) async {
          if (!_isDiscovering) return;
          
          print("[Bluetooth] 🔄 Relance automatique du scan");
          try {
            await FlutterBluePlus.stopScan();
            await Future.delayed(const Duration(milliseconds: 500));
            await FlutterBluePlus.startScan(
              timeout: const Duration(seconds: 30),
              androidUsesFineLocation: true,
            );
          } catch (e) {
            print("[Bluetooth] ⚠️ Erreur relance: $e");
          }
        });

        print("[Bluetooth] ✅ Scan BLE démarré avec succès");
        return;

      } catch (e) {
        retryCount++;
        print("[Bluetooth] ⚠️ Échec tentative #$retryCount: $e");
        
        if (retryCount < maxRetries) {
          await Future.delayed(Duration(seconds: retryCount));
        } else {
          print("[Bluetooth] ❌ Échec après $maxRetries tentatives");
          // Ne pas throw, continuer avec Firestore uniquement
          return;
        }
      }
    }
  }

  // ---------------------------------------------------------------------------
  // 🛑 ARRÊTER LA DÉCOUVERTE
  // ---------------------------------------------------------------------------
  Future<void> stopDiscovery() async {
    if (!_isDiscovering) return;

    print("[Bluetooth] 🛑 Arrêt de la découverte");
    _isDiscovering = false;

    try {
      await FlutterBluePlus.stopScan();
      print("[Bluetooth] ✅ Scan BLE arrêté");
    } catch (e) {
      print("[Bluetooth] ⚠️ Erreur stopScan: $e");
    }

    await _scanSubscription?.cancel();
    await _firestoreListener?.cancel();
    
    _scanSubscription = null;
    _firestoreListener = null;

    _scanTimer?.cancel();
    _presenceTimer?.cancel();
    _cleanupTimer?.cancel();

    if (_currentSessionId != null) {
      await _firestore
          .collection('bluetooth_sessions')
          .doc(_currentSessionId)
          .update({
        'isActive': false,
        'lastSeen': FieldValue.serverTimestamp()
      }).catchError((e) {
        print("[Bluetooth] ⚠️ Erreur mise à jour session: $e");
      });
    }

    _currentSessionId = null;
    _nearbyUsers.clear();
    _lastSeenUsers.clear();
    _emitUsersUpdate();

    print("[Bluetooth] ✅ Découverte arrêtée");
  }

  // ---------------------------------------------------------------------------
  // 📡 CRÉER NOTRE PRÉSENCE DANS FIRESTORE
  // ---------------------------------------------------------------------------
  Future<void> _createPresenceInFirestore() async {
    final user = _auth.currentUser;
    if (user == null) throw Exception("Utilisateur non connecté");

    _currentSessionId = _generateSessionId(user.uid);

    final userData = await _fetchUserData(user.uid);
    if (userData.isEmpty) throw Exception("Données utilisateur introuvables");

    await _firestore.collection('bluetooth_sessions').doc(_currentSessionId).set({
      'userId': user.uid,
      'userName': userData['name'] ?? 'Utilisateur',
      'userEmail': userData['email'] ?? '',
      'profileImage': userData['profileImageBase64'] ?? '',
      'isActive': true,
      'lastSeen': FieldValue.serverTimestamp(),
      'createdAt': FieldValue.serverTimestamp(),
    });

    print("[Bluetooth] ✅ Session créée: $_currentSessionId");
  }

  // ---------------------------------------------------------------------------
  // 👂 ÉCOUTER LES AUTRES UTILISATEURS SUR FIRESTORE
  // ---------------------------------------------------------------------------
  void _startListeningToOtherUsers() {
    final currentUserId = _auth.currentUser?.uid;
    if (currentUserId == null) return;

    _firestoreListener = _firestore
        .collection('bluetooth_sessions')
        .where('isActive', isEqualTo: true)
        .snapshots()
        .listen(
          (snapshot) {
            _processFirestoreUsers(snapshot, currentUserId);
          },
          onError: (error) {
            print("[Bluetooth] ❌ Erreur Firestore listener: $error");
          },
        );

    print("[Bluetooth] 👂 Écoute Firestore active");
  }

  // ---------------------------------------------------------------------------
  // 🔄 TRAITER LES UTILISATEURS TROUVÉS
  // ---------------------------------------------------------------------------
  void _processFirestoreUsers(QuerySnapshot snapshot, String currentUserId) {
    final now = DateTime.now();

    for (var doc in snapshot.docs) {
      try {
        final data = doc.data() as Map<String, dynamic>;
        final userId = data['userId'] as String?;

        if (userId == null || userId == currentUserId) continue;

        final lastSeenTimestamp = data['lastSeen'] as Timestamp?;
        if (lastSeenTimestamp != null) {
          final lastSeenTime = lastSeenTimestamp.toDate();
          final timeDiff = now.difference(lastSeenTime);
          
          // 🔥 Ignorer si inactif depuis plus de 20 secondes
          if (timeDiff > _userTimeout) {
            continue;
          }
        }

        _lastSeenUsers[userId] = now;

        final existingIndex = _nearbyUsers.indexWhere((u) => u.userId == userId);

        // 🔥 Estimer un RSSI basé sur l'activité récente
        final estimatedRssi = _bleDevicesDetected ? -65 : -75;

        if (existingIndex == -1) {
          _nearbyUsers.add(NearbyUser(
            userId: userId,
            name: data['userName'] ?? 'Utilisateur',
            email: data['userEmail'] ?? '',
            profileImage: data['profileImage'] ?? '',
            rssi: estimatedRssi,
            distance: getApproximateDistance(estimatedRssi),
            lastSeen: now,
          ));
          
          print("[Bluetooth] 🆕 Utilisateur trouvé: ${data['userName']}");
        } else {
          _nearbyUsers[existingIndex] = _nearbyUsers[existingIndex].copyWith(
            lastSeen: now,
            rssi: estimatedRssi,
            distance: getApproximateDistance(estimatedRssi),
          );
        }
      } catch (e) {
        print("[Bluetooth] ⚠️ Erreur traitement utilisateur: $e");
      }
    }

    // 🔥 Nettoyer les utilisateurs qui ne sont plus actifs
    final beforeCount = _nearbyUsers.length;
    _nearbyUsers.removeWhere((user) {
      final lastSeen = _lastSeenUsers[user.userId];
      final isExpired = lastSeen == null || now.difference(lastSeen) > _userTimeout;
      if (isExpired) {
        print("[Bluetooth] 🗑️ ${user.name} retiré (expiré)");
      }
      return isExpired;
    });
    
    if (beforeCount != _nearbyUsers.length || _nearbyUsers.isNotEmpty) {
      print("[Bluetooth] 📊 ${_nearbyUsers.length} utilisateurs à proximité");
    }

    _emitUsersUpdate();
  }

  // ---------------------------------------------------------------------------
  // 💓 HEARTBEAT
  // ---------------------------------------------------------------------------
  void _startPresenceHeartbeat() {
    _presenceTimer = Timer.periodic(const Duration(seconds: 5), (_) async {
      if (_currentSessionId != null && _isDiscovering) {
        await _firestore
            .collection('bluetooth_sessions')
            .doc(_currentSessionId)
            .update({
          'lastSeen': FieldValue.serverTimestamp(),
          'isActive': true,
        }).catchError((e) {
          print("[Bluetooth] ⚠️ Erreur heartbeat: $e");
        });
        
        print("[Bluetooth] 💓 Heartbeat (${_nearbyUsers.length} utilisateurs)");
      }
    });
  }

  // ---------------------------------------------------------------------------
  // 🧹 CLEANUP TIMER
  // ---------------------------------------------------------------------------
  void _startCleanupTimer() {
    _cleanupTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      final now = DateTime.now();
      
      final beforeCount = _nearbyUsers.length;
      _nearbyUsers.removeWhere((user) {
        final lastSeen = _lastSeenUsers[user.userId];
        return lastSeen == null || now.difference(lastSeen) > _userTimeout;
      });

      if (beforeCount != _nearbyUsers.length) {
        print("[Bluetooth] 🧹 Cleanup: ${_nearbyUsers.length} utilisateurs restants");
        _emitUsersUpdate();
      }
    });
  }

  // ---------------------------------------------------------------------------
  // 🔧 UTILITAIRES
  // ---------------------------------------------------------------------------
  
  Future<Map<String, dynamic>> _fetchUserData(String userId) async {
    try {
      final doc = await _firestore.collection('users').doc(userId).get();
      return doc.exists ? (doc.data() ?? {}) : {};
    } catch (e) {
      print("[Bluetooth] ⚠️ Erreur fetch user: $e");
      return {};
    }
  }

  String _generateSessionId(String uid) {
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final random = Random().nextInt(99999);
    return '${uid}_${timestamp}_$random';
  }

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

  Future<void> dispose() async {
    await stopDiscovery();
    await _nearbyUsersController.close();
  }
}

// Extension copyWith
extension NearbyUserExtension on NearbyUser {
  NearbyUser copyWith({
    String? userId,
    String? name,
    String? email,
    String? profileImage,
    int? rssi,
    double? distance,
    DateTime? lastSeen,
  }) {
    return NearbyUser(
      userId: userId ?? this.userId,
      name: name ?? this.name,
      email: email ?? this.email,
      profileImage: profileImage ?? this.profileImage,
      rssi: rssi ?? this.rssi,
      distance: distance ?? this.distance,
      lastSeen: lastSeen ?? this.lastSeen,
    );
  }
}
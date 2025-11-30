import 'package:flutter/material.dart';
import 'package:konvo/services/bluetooth_discovery_fixed.dart'; // 🔥 NOUVEAU NOM
import 'package:google_fonts/google_fonts.dart';
import 'package:konvo/theme/app_theme.dart';
import 'package:konvo/services/friend_service.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:konvo/models/nearby_user.dart';
import 'dart:convert';

class FinalNearbyUsersScreen extends StatefulWidget {
  const FinalNearbyUsersScreen({super.key});

  @override
  State<FinalNearbyUsersScreen> createState() => _FinalNearbyUsersScreenState();
}

class _FinalNearbyUsersScreenState extends State<FinalNearbyUsersScreen>
    with TickerProviderStateMixin {
  final FixedBluetoothDiscoveryService _bluetoothService =
      FixedBluetoothDiscoveryService();
  final FriendService _friendService = FriendService();
  final FirebaseAuth _auth = FirebaseAuth.instance;
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;

  bool _isScanning = false;
  String _statusMessage = 'Appuyez pour rechercher des utilisateurs';
  Map<String, dynamic>? _currentUserData;

  late AnimationController _radarController;
  late AnimationController _pulseController;

  final Set<String> _sentRequests = {};

  @override
  void initState() {
    super.initState();
    _radarController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 3),
    );
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1500),
    )..repeat(reverse: true);
    _loadCurrentUserData();
  }

  Future<void> _loadCurrentUserData() async {
    final user = _auth.currentUser;
    if (user != null) {
      final doc = await _firestore.collection('users').doc(user.uid).get();
      if (doc.exists && mounted) {
        setState(() {
          _currentUserData = doc.data();
        });
      }
    }
  }

  @override
  void dispose() {
    _radarController.dispose();
    _pulseController.dispose();
    _bluetoothService.dispose();
    super.dispose();
  }

  Future<void> _toggleScanning() async {
    if (_isScanning) {
      await _stopScanning();
    } else {
      await _startScanning();
    }
  }

  Future<void> _startScanning() async {
    try {
      setState(() {
        _statusMessage = 'Vérification des permissions...';
      });

      final hasPermissions = await _bluetoothService
          .checkAndRequestPermissions();
      if (!hasPermissions) {
        _showPermissionDialog();
        return;
      }

      setState(() {
        _statusMessage = 'Démarrage de la découverte...';
      });

      await _bluetoothService.startDiscovery();

      if (mounted) {
        setState(() {
          _isScanning = true;
          _statusMessage = 'Recherche active • Rapprochez vos téléphones';
        });
        _radarController.repeat();
      }

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Row(
            children: [
              Icon(Icons.check_circle, color: Colors.white),
              const SizedBox(width: 12),
              Expanded(child: Text('Recherche démarrée avec succès')),
            ],
          ),
          backgroundColor: Colors.green,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
          duration: const Duration(seconds: 3),
        ),
      );
    } catch (e) {
      setState(() {
        _statusMessage = 'Erreur: ${e.toString()}';
        _isScanning = false;
      });

      _showErrorDialog(e.toString());
    }
  }

  void _showPermissionDialog() {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        backgroundColor: AppTheme.cardDark,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: Colors.orange, size: 28),
            const SizedBox(width: 12),
            Text(
              'Permissions requises',
              style: GoogleFonts.orbitron(color: Colors.white, fontSize: 18),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Pour découvrir des utilisateurs à proximité, l\'application a besoin de :',
              style: GoogleFonts.inter(
                color: AppTheme.textSecondary,
                fontSize: 14,
              ),
            ),
            const SizedBox(height: 16),
            _buildPermissionItem(
              'Bluetooth',
              'Scanner les appareils à proximité',
            ),
            _buildPermissionItem('Localisation', 'Requis par Android pour BLE'),
            const SizedBox(height: 16),
            Text(
              '⚠️ Sans ces permissions, la découverte ne fonctionnera pas.',
              style: GoogleFonts.inter(
                color: Colors.orange,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(
              'Annuler',
              style: GoogleFonts.inter(color: AppTheme.textSecondary),
            ),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.primaryCyan,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            onPressed: () async {
              Navigator.pop(context);
              await _startScanning();
            },
            child: Text(
              'Autoriser',
              style: GoogleFonts.inter(
                color: Colors.white,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPermissionItem(String title, String description) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: AppTheme.primaryCyan.withOpacity(0.2),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(
              title == 'Bluetooth' ? Icons.bluetooth : Icons.location_on,
              color: AppTheme.primaryCyan,
              size: 20,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: GoogleFonts.inter(
                    color: Colors.white,
                    fontWeight: FontWeight.w600,
                    fontSize: 14,
                  ),
                ),
                Text(
                  description,
                  style: GoogleFonts.inter(
                    color: AppTheme.textSecondary,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _stopScanning() async {
    await _bluetoothService.stopDiscovery();
    _radarController.stop();

    if (mounted) {
      setState(() {
        _isScanning = false;
        _statusMessage = 'Recherche arrêtée';
        _sentRequests.clear();
      });
    }

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Recherche arrêtée'),
        backgroundColor: Colors.grey[700],
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  void _showErrorDialog(String error) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppTheme.cardDark,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(
          children: [
            Icon(Icons.error_outline, color: Colors.red),
            const SizedBox(width: 12),
            Text('Erreur', style: GoogleFonts.orbitron(color: Colors.white)),
          ],
        ),
        content: Text(
          error,
          style: GoogleFonts.inter(color: AppTheme.textSecondary, fontSize: 14),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(
              'OK',
              style: GoogleFonts.inter(
                color: AppTheme.primaryCyan,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _sendFriendRequest(NearbyUser user) async {
    if (_sentRequests.contains(user.userId)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Demande déjà envoyée à ${user.name}'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    try {
      if (_currentUserData == null) {
        throw Exception('Impossible de charger votre profil');
      }

      await _friendService.sendFriendRequest(
        fromUserId: _auth.currentUser!.uid,
        toUserId: user.userId,
        fromUserInfo: {
          'name': _currentUserData!['name'] ?? '',
          'email': _currentUserData!['email'] ?? '',
          'profileImage': _currentUserData!['profileImageBase64'] ?? '',
        },
        toUserInfo: {
          'name': user.name,
          'email': user.email,
          'profileImage': user.profileImage,
        },
      );

      setState(() {
        _sentRequests.add(user.userId);
      });

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Row(
            children: [
              Icon(Icons.check_circle, color: Colors.white),
              const SizedBox(width: 12),
              Expanded(child: Text('Demande envoyée à ${user.name} ✓')),
            ],
          ),
          backgroundColor: Colors.green,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
      );
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Erreur: ${e.toString()}'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.darkBackground,
      appBar: AppBar(
        backgroundColor: AppTheme.cardDark,
        elevation: 0,
        title: Text(
          'Découvrir à proximité',
          style: GoogleFonts.orbitron(
            color: Colors.white,
            fontSize: 20,
            fontWeight: FontWeight.bold,
          ),
        ),
        centerTitle: true,
        actions: [
          IconButton(
            icon: Icon(Icons.help_outline, color: AppTheme.textSecondary),
            onPressed: _showHelpDialog,
          ),
        ],
      ),
      body: Column(
        children: [
          _buildRadarSection(),
          _buildScanButton(),
          Expanded(child: _buildUsersList()),
        ],
      ),
    );
  }

  Widget _buildRadarSection() {
    return Container(
      margin: const EdgeInsets.all(20),
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            AppTheme.primaryCyan.withOpacity(0.2),
            AppTheme.primaryPurple.withOpacity(0.2),
          ],
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: _isScanning ? AppTheme.primaryCyan : AppTheme.textSecondary,
          width: 2,
        ),
        boxShadow: _isScanning
            ? [
                BoxShadow(
                  color: AppTheme.primaryCyan.withOpacity(0.4),
                  blurRadius: 20,
                  spreadRadius: 2,
                ),
              ]
            : [],
      ),
      child: Column(
        children: [
          Stack(
            alignment: Alignment.center,
            children: [
              if (_isScanning)
                ScaleTransition(
                  scale: _pulseController,
                  child: Container(
                    width: 100,
                    height: 100,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: AppTheme.primaryCyan.withOpacity(0.1),
                    ),
                  ),
                ),
              if (_isScanning)
                RotationTransition(
                  turns: _radarController,
                  child: Icon(
                    Icons.radar,
                    size: 60,
                    color: AppTheme.primaryCyan,
                  ),
                )
              else
                Icon(
                  Icons.bluetooth_searching,
                  size: 60,
                  color: AppTheme.textSecondary,
                ),
            ],
          ),
          const SizedBox(height: 16),
          Text(
            _isScanning ? 'Scan actif' : 'Prêt',
            style: GoogleFonts.orbitron(
              color: Colors.white,
              fontSize: 22,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            _statusMessage,
            style: GoogleFonts.inter(
              color: AppTheme.textSecondary,
              fontSize: 14,
            ),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  Widget _buildScanButton() {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
      width: double.infinity,
      height: 56,
      decoration: BoxDecoration(
        gradient: _isScanning
            ? LinearGradient(colors: [Colors.red.shade400, Colors.red.shade600])
            : AppTheme.secondaryGradient,
        borderRadius: BorderRadius.circular(15),
        boxShadow: [
          BoxShadow(
            color: (_isScanning ? Colors.red : AppTheme.primaryPurple)
                .withOpacity(0.4),
            blurRadius: 15,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      child: TextButton(
        onPressed: _toggleScanning,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              _isScanning ? Icons.stop_circle : Icons.bluetooth_searching,
              color: Colors.white,
              size: 24,
            ),
            const SizedBox(width: 12),
            Text(
              _isScanning ? 'Arrêter' : 'Rechercher',
              style: GoogleFonts.orbitron(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: Colors.white,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildUsersList() {
    return StreamBuilder<List<NearbyUser>>(
      stream: _bluetoothService.nearbyUsersStream,
      builder: (context, snapshot) {
        if (!snapshot.hasData || snapshot.data!.isEmpty) {
          return _buildEmptyState();
        }

        final users = snapshot.data!;

        return ListView.builder(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
          itemCount: users.length,
          itemBuilder: (context, index) {
            return _buildUserCard(users[index]);
          },
        );
      },
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(40),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.person_search,
              size: 100,
              color: AppTheme.textSecondary.withOpacity(0.3),
            ),
            const SizedBox(height: 24),
            Text(
              _isScanning
                  ? 'Recherche en cours...'
                  : 'Aucun utilisateur trouvé',
              style: GoogleFonts.orbitron(
                color: AppTheme.textPrimary,
                fontSize: 20,
                fontWeight: FontWeight.w600,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            Text(
              _isScanning
                  ? 'Assurez-vous que l\'autre personne a aussi lancé la recherche'
                  : 'Lancez la recherche pour découvrir des utilisateurs à proximité',
              style: GoogleFonts.inter(
                color: AppTheme.textSecondary,
                fontSize: 14,
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildUserCard(NearbyUser user) {
    final hasPhoto = user.profileImage.isNotEmpty;
    final firstLetter = user.name.isNotEmpty ? user.name[0].toUpperCase() : '?';
    final distance = _bluetoothService.getApproximateDistance(user.rssi);
    final signalStrength = _bluetoothService.getSignalStrength(user.rssi);
    final alreadySent = _sentRequests.contains(user.userId);

    final currentUserId = _auth.currentUser!.uid;

    // 🔥 Vérifier l'amitié dans les DEUX sens
    return StreamBuilder<QuerySnapshot>(
      stream: _firestore
          .collection('friends')
          .where('userId', isEqualTo: currentUserId)
          .where('friendId', isEqualTo: user.userId)
          .snapshots(),
      builder: (context, friendSnapshot1) {
        return StreamBuilder<QuerySnapshot>(
          stream: _firestore
              .collection('friends')
              .where('userId', isEqualTo: user.userId)
              .where('friendId', isEqualTo: currentUserId)
              .snapshots(),
          builder: (context, friendSnapshot2) {
            return StreamBuilder<QuerySnapshot>(
              stream: _firestore
                  .collection('friend_requests')
                  .where('fromUserId', isEqualTo: currentUserId)
                  .where('toUserId', isEqualTo: user.userId)
                  .where('status', isEqualTo: 'pending')
                  .snapshots(),
              builder: (context, requestSnapshot) {
                // Déterminer l'état
                final isAlreadyFriend =
                    (friendSnapshot1.hasData &&
                        friendSnapshot1.data!.docs.isNotEmpty) ||
                    (friendSnapshot2.hasData &&
                        friendSnapshot2.data!.docs.isNotEmpty);

                final hasPendingRequest =
                    requestSnapshot.hasData &&
                    requestSnapshot.data!.docs.isNotEmpty;

                // 🔥 DEBUG: Afficher l'état
                print("[Friend Status] User: ${user.name}");
                print("  - isFriend: $isAlreadyFriend");
                print("  - hasPendingRequest: $hasPendingRequest");
                print(
                  "  - friendSnapshot1 docs: ${friendSnapshot1.data?.docs.length ?? 0}",
                );
                print(
                  "  - friendSnapshot2 docs: ${friendSnapshot2.data?.docs.length ?? 0}",
                );

                return _buildUserCardContent(
                  user,
                  hasPhoto,
                  firstLetter,
                  distance,
                  signalStrength,
                  isAlreadyFriend,
                  hasPendingRequest || alreadySent,
                );
              },
            );
          },
        );
      },
    );
  }

  Widget _buildUserCardContent(
    NearbyUser user,
    bool hasPhoto,
    String firstLetter,
    double distance,
    String signalStrength,
    bool isAlreadyFriend,
    bool hasPendingRequest,
  ) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: AppTheme.cardDark,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isAlreadyFriend
              ? Colors.green.withOpacity(0.5)
              : AppTheme.primaryCyan.withOpacity(0.3),
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: isAlreadyFriend
                ? Colors.green.withOpacity(0.1)
                : AppTheme.primaryCyan.withOpacity(0.1),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: ListTile(
        contentPadding: const EdgeInsets.all(12),
        leading: Stack(
          children: [
            CircleAvatar(
              radius: 30,
              backgroundColor: hasPhoto
                  ? Colors.transparent
                  : AppTheme.primaryCyan,
              backgroundImage: hasPhoto
                  ? MemoryImage(base64Decode(user.profileImage))
                  : null,
              child: !hasPhoto
                  ? Text(
                      firstLetter,
                      style: GoogleFonts.inter(
                        color: Colors.white,
                        fontSize: 24,
                        fontWeight: FontWeight.bold,
                      ),
                    )
                  : null,
            ),
            Positioned(
              bottom: 0,
              right: 0,
              child: Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  gradient: isAlreadyFriend
                      ? LinearGradient(
                          colors: [Colors.green, Colors.green.shade700],
                        )
                      : AppTheme.primaryGradient,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  isAlreadyFriend
                      ? Icons.check_circle
                      : Icons.bluetooth_connected,
                  color: Colors.white,
                  size: 14,
                ),
              ),
            ),
          ],
        ),
        title: Row(
          children: [
            Text(
              user.name,
              style: GoogleFonts.inter(
                color: AppTheme.textPrimary,
                fontWeight: FontWeight.w700,
                fontSize: 17,
              ),
            ),
            if (isAlreadyFriend) ...[
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.green.withOpacity(0.2),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: Colors.green, width: 1),
                ),
                child: Text(
                  'Ami',
                  style: GoogleFonts.inter(
                    color: Colors.green,
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ],
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 4),
            Text(
              user.email,
              style: GoogleFonts.inter(
                color: AppTheme.textSecondary,
                fontSize: 13,
              ),
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: _getSignalColor(user.rssi).withOpacity(0.2),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: _getSignalColor(user.rssi), width: 1),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.signal_cellular_alt,
                    size: 12,
                    color: _getSignalColor(user.rssi),
                  ),
                  const SizedBox(width: 4),
                  Text(
                    '$signalStrength • ${distance.toStringAsFixed(1)}m',
                    style: GoogleFonts.inter(
                      color: _getSignalColor(user.rssi),
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        trailing: _buildActionButton(user, isAlreadyFriend, hasPendingRequest),
      ),
    );
  }

  Widget _buildActionButton(
    NearbyUser user,
    bool isAlreadyFriend,
    bool hasPendingRequest,
  ) {
    if (isAlreadyFriend) {
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Colors.green.withOpacity(0.2),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.green, width: 1),
        ),
        child: Icon(Icons.check_circle, color: Colors.green, size: 24),
      );
    } else if (hasPendingRequest) {
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Colors.orange.withOpacity(0.2),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.orange, width: 1),
        ),
        child: Icon(Icons.schedule, color: Colors.orange, size: 24),
      );
    } else {
      return Container(
        decoration: BoxDecoration(
          gradient: AppTheme.primaryGradient,
          borderRadius: BorderRadius.circular(12),
        ),
        child: IconButton(
          icon: Icon(Icons.person_add, color: Colors.white),
          onPressed: () => _sendFriendRequest(user),
        ),
      );
    }
  }

  Color _getSignalColor(int rssi) {
    if (rssi > -50) return Colors.green;
    if (rssi > -70) return Colors.orange;
    return Colors.red;
  }

  void _showHelpDialog() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppTheme.cardDark,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(
          children: [
            Icon(Icons.help_outline, color: AppTheme.primaryCyan),
            const SizedBox(width: 12),
            Text(
              'Comment ça marche ?',
              style: GoogleFonts.orbitron(color: Colors.white, fontSize: 18),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              _buildHelpStep('1', 'Activez le Bluetooth'),
              _buildHelpStep('2', 'Accordez les permissions'),
              _buildHelpStep('3', 'Les deux utilisateurs lancent la recherche'),
              _buildHelpStep('4', 'Les profils apparaissent automatiquement'),
              _buildHelpStep('5', 'Appuyez sur + pour envoyer une demande'),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(
              'Compris',
              style: GoogleFonts.inter(
                color: AppTheme.primaryCyan,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHelpStep(String number, String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              gradient: AppTheme.primaryGradient,
              shape: BoxShape.circle,
            ),
            child: Center(
              child: Text(
                number,
                style: GoogleFonts.inter(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                  fontSize: 14,
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              text,
              style: GoogleFonts.inter(
                color: AppTheme.textSecondary,
                fontSize: 14,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

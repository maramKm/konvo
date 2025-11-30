class NearbyUser {
  final String userId;
  final String name;
  final String email;
  final String profileImage;
  final int rssi;
  final double distance;
  final DateTime lastSeen; // ⚠️ Ajouter ce champ

  NearbyUser({
    required this.userId,
    required this.name,
    required this.email,
    required this.profileImage,
    required this.rssi,
    required this.distance,
    required this.lastSeen,
  });
}
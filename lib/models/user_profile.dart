import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:uuid/uuid.dart';
// ...other necessary imports...

/// UserProfile model for GoalX app using Hive for local storage
/// Represents a user's profile information including authentication and app preferences
class UserProfile {
  int id = 0;

  // Firebase UID as unique identifier
  String firebaseUid;

  // UUID for cross-platform identification
  String uuid;

  String name;
  String? email;
  String? photoUrl;

  // Store as JSON strings for Hive compatibility
  String income; // JSON string of income data
  String expenses; // JSON string of expense data

  String preferredCurrency;
  int themePreferenceIndex; // Store ThemeMode as index
  bool isAnonymous;
  String linkedProviders; // JSON string of provider list

  DateTime createdAt;

  DateTime? lastSignInAt;

  DateTime updatedAt;

  // Firebase sync fields
  DateTime? lastSyncAt;

  bool needsSync;
  bool isDeleted; // For soft delete

  UserProfile({
    required this.firebaseUid,
    required this.name,
    this.email,
    this.photoUrl,
    this.income = '[]',
    this.expenses = '[]',
    required this.preferredCurrency,
    ThemeMode themePreference = ThemeMode.system,
    this.isAnonymous = false,
    String linkedProviders = '',
    required this.createdAt,
    this.lastSignInAt,
    String? uuid,
    DateTime? updatedAt,
    this.lastSyncAt,
    this.needsSync = false,
    this.isDeleted = false,
  })  : uuid = uuid ?? const Uuid().v4(),
        themePreferenceIndex = themePreference.index,
        linkedProviders = linkedProviders,
        updatedAt = updatedAt ?? DateTime.now();

  // Helper methods for JSON encoding/decoding
  static String _encodeProviders(List<String> providers) {
    return providers.join(',');
  }

  List<String> get decodedLinkedProviders {
    return linkedProviders.isEmpty ? [] : linkedProviders.split(',');
  }

  ThemeMode get themePreference {
    return ThemeMode.values[themePreferenceIndex];
  }

  set themePreference(ThemeMode mode) {
    themePreferenceIndex = mode.index;
    touch();
  }

  /// Update timestamp when entity is modified
  void touch() {
    updatedAt = DateTime.now();
    needsSync = true;
  }

  /// Create a UserProfile from Firebase User
  factory UserProfile.fromFirebaseUser(
    User user, {
    String income = '[]',
    String expenses = '[]',
    String preferredCurrency = 'USD',
    ThemeMode themePreference = ThemeMode.system,
  }) {
    return UserProfile(
      firebaseUid: user.uid,
      name: user.displayName?.trim().isNotEmpty == true
          ? user.displayName!.trim()
          : (user.isAnonymous ? 'Guest' : 'User'),
      email: user.email,
      photoUrl: user.photoURL,
      income: income,
      expenses: expenses,
      preferredCurrency: preferredCurrency,
      themePreference: themePreference,
      isAnonymous: user.isAnonymous,
      linkedProviders: _encodeProviders(
          user.providerData.map((info) => info.providerId).toList()),
      createdAt: user.metadata.creationTime ?? DateTime.now(),
      lastSignInAt: user.metadata.lastSignInTime,
    );
  }

  /// Create a copy of this UserProfile with updated values
  UserProfile copyWith({
    String? firebaseUid,
    String? name,
    String? email,
    String? photoUrl,
    String? income,
    String? expenses,
    String? preferredCurrency,
    ThemeMode? themePreference,
    bool? isAnonymous,
    List<String>? linkedProviders,
    DateTime? createdAt,
    DateTime? lastSignInAt,
    DateTime? updatedAt,
    DateTime? lastSyncAt,
    bool? needsSync,
    bool? isDeleted,
  }) {
    final newProfile = UserProfile(
      firebaseUid: firebaseUid ?? this.firebaseUid,
      name: name ?? this.name,
      email: email ?? this.email,
      photoUrl: photoUrl ?? this.photoUrl,
      income: income ?? this.income,
      expenses: expenses ?? this.expenses,
      preferredCurrency: preferredCurrency ?? this.preferredCurrency,
      themePreference: themePreference ?? this.themePreference,
      isAnonymous: isAnonymous ?? this.isAnonymous,
      linkedProviders: linkedProviders != null
          ? _encodeProviders(linkedProviders)
          : this.linkedProviders,
      createdAt: createdAt ?? this.createdAt,
      lastSignInAt: lastSignInAt ?? this.lastSignInAt,
      uuid: uuid,
      updatedAt: updatedAt,
      lastSyncAt: lastSyncAt ?? this.lastSyncAt,
      needsSync: needsSync ?? this.needsSync,
      isDeleted: isDeleted ?? this.isDeleted,
    );
    newProfile.id = id;
    return newProfile;
  }

  /// Convert to JSON for Firebase sync
  Map<String, dynamic> toFirebaseJson() {
    return {
      'firebaseUid': firebaseUid,
      'uuid': uuid,
      'name': name,
      'email': email,
      'photoUrl': photoUrl,
      'income': income,
      'expenses': expenses,
      'preferredCurrency': preferredCurrency,
      'themePreferenceIndex': themePreferenceIndex,
      'isAnonymous': isAnonymous,
      'linkedProviders': linkedProviders,
      'createdAt': createdAt.toIso8601String(),
      'lastSignInAt': lastSignInAt?.toIso8601String(),
      'updatedAt': updatedAt.toIso8601String(),
      'isDeleted': isDeleted,
    };
  }

  /// Create from Firebase JSON
  factory UserProfile.fromFirebaseJson(Map<String, dynamic> json) {
    return UserProfile(
      firebaseUid: json['firebaseUid'] as String,
      uuid: json['uuid'] as String,
      name: json['name'] as String,
      email: json['email'] as String?,
      photoUrl: json['photoUrl'] as String?,
      income: json['income'] as String? ?? '[]',
      expenses: json['expenses'] as String? ?? '[]',
      preferredCurrency: json['preferredCurrency'] as String? ?? 'USD',
      themePreference:
          ThemeMode.values[json['themePreferenceIndex'] as int? ?? 0],
      isAnonymous: json['isAnonymous'] as bool? ?? false,
      linkedProviders: (json['linkedProviders'] as String? ?? ''),
      createdAt: DateTime.parse(json['createdAt'] as String),
      lastSignInAt: json['lastSignInAt'] != null
          ? DateTime.parse(json['lastSignInAt'] as String)
          : null,
      updatedAt: json['updatedAt'] != null
          ? DateTime.parse(json['updatedAt'] as String)
          : DateTime.now(),
      isDeleted: json['isDeleted'] as bool? ?? false,
    );
  }

  /// Check if user has linked a specific provider
  bool hasProvider(String providerId) {
    return decodedLinkedProviders.contains(providerId);
  }

  /// Check if user has Google linked
  bool get hasGoogle => hasProvider('google.com');

  /// Check if user has Apple linked
  bool get hasApple => hasProvider('apple.com');

  /// Check if user can link more providers (not anonymous)
  bool get canLinkProviders => !isAnonymous;

  /// Get display name for UI
  String get displayName {
    if (isAnonymous) return 'Guest User';
    if (name.trim().isNotEmpty) return name.trim();
    final emailLocalPart = email?.trim().split('@').first ?? '';
    if (emailLocalPart.isNotEmpty) return emailLocalPart;
    return 'User';
  }

  /// Get initials for avatar
  String get initials {
    if (isAnonymous) return 'G';
    final nameParts = displayName.trim().split(RegExp(r'\s+'));
    if (nameParts.length >= 2) {
      return '${nameParts[0][0]}${nameParts[1][0]}'.toUpperCase();
    }
    return nameParts[0][0].toUpperCase();
  }

  @override
  String toString() {
    return 'UserProfile(id: $id, firebaseUid: $firebaseUid, name: $name, email: $email, isAnonymous: $isAnonymous, providers: ${decodedLinkedProviders})';
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is UserProfile && other.firebaseUid == firebaseUid;
  }

  @override
  int get hashCode => firebaseUid.hashCode;
}

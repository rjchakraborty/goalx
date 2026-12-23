import 'dart:async';

import 'package:get/get.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart'
    show kDebugMode, kIsWeb, visibleForTesting;
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_functions/cloud_functions.dart';
import '../models/user_profile.dart';
import '../firebase/firebase_controller.dart';
import '../database/DBHelper.dart';
import '../services/firebase_sync_service.dart';
import '../services/form_draft_store.dart';
import '../services/notification_service.dart';
import '../services/sync_outbox_service.dart';
import '../services/sync_outbox_contract.dart';
import '../services/financial_sync_operation.dart';
import '../services/legacy_finance_review.dart';
import '../widgets/legacy_finance_review_dialog.dart';
import '../services/finance_owner_guard.dart';
import '../services/account_deletion_request.dart';
import '../storage/key_value_store.dart';
import '../services/flow_diagnostics.dart';
import '../services/profile_photo_service.dart';
import '../modules/ai_chatbot/controllers/conversation_list_controller.dart';
import '../modules/ai_chatbot/services/conversation_memory_service.dart';
import '../utils/common_utils.dart';
import 'account_controller.dart';
import 'goal_controller.dart';
import 'transaction_controller.dart';

enum InitialFinanceSyncState { idle, pending, failed }

/// Controller to manage user profile, authentication state, and sync with Firebase
class UserProfileController extends GetxController {
  static UserProfileController get to => Get.find();

  // Reactive user profile
  final Rxn<UserProfile> currentUserProfile = Rxn<UserProfile>();

  // Loading states
  final RxBool isLoading = false.obs;
  final RxBool isSyncing = false.obs;
  final RxBool isDeletingAccount = false.obs;
  final Rx<InitialFinanceSyncState> initialFinanceSyncState =
      InitialFinanceSyncState.idle.obs;
  final RxInt _downloadedFinanceGeneration = (-1).obs;

  // Empty lists are confirmed after the current download and controller refresh.
  // Upload completion, edit admission and sign-out still use the real sync state.
  InitialFinanceSyncState get initialFinancePresentationState {
    final state = initialFinanceSyncState.value;
    if (kIsWeb &&
        state == InitialFinanceSyncState.pending &&
        _downloadedFinanceGeneration.value == _initialFinanceSyncGeneration) {
      return InitialFinanceSyncState.idle;
    }
    return state;
  }

  // Services
  late FirebaseSyncService _syncService;

  String? _lastFullSyncUid;
  Future<void>? _activeFullDataSync;
  String? _initialFinanceSyncUid;
  int _initialFinanceSyncGeneration = 0;
  int _authGeneration = 0;
  Future<void>? _profileHydration;
  Completer<void> _profileHydrationChanged = Completer<void>();
  String? _profileHydrationUid;
  int? _profileHydrationGeneration;
  bool _profileHydrationFailed = false;
  Future<void>? _manualSync;
  Object? _manualSyncToken;
  String? _manualSyncUid;
  int? _manualSyncEpoch;

  @override
  void onInit() {
    super.onInit();
    _syncService = FirebaseSyncService();
    _initializeUserProfile();
  }

  /// Initialize user profile by listening to Firebase auth changes
  void _initializeUserProfile() {
    // Listen to Firebase auth state changes
    ever(FirebaseController.to.firebaseUser, _handleAuthStateChange);

    // Initialize with current Firebase user if available
    final currentUser = FirebaseController.to.firebaseUser.value;
    if (currentUser != null) {
      _handleAuthStateChange(currentUser);
    }
  }

  /// Handle Firebase auth state changes
  Future<void> _handleAuthStateChange(User? user) async {
    // Ignore stale stream events. The controller publishes the settled Auth
    // identity only after its durable finance transition has completed.
    if (FirebaseAuth.instance.currentUser?.uid != user?.uid) return;
    if (user != null && !FinanceOwnerGuard.instance.isActiveFor(user.uid)) {
      currentUserProfile.value = null;
      initialFinanceSyncState.value = InitialFinanceSyncState.failed;
      return;
    }
    final authGeneration = ++_authGeneration;
    if (user != null) {
      if (!user.isAnonymous && _lastFullSyncUid != user.uid) {
        _markInitialFinanceSyncPending(user.uid);
      }
      try {
        await _startProfileHydration(user, authGeneration);
      } catch (_) {
        // Profile loading reports its failure. Keep the original failed future
        // available to a manual sync already waiting for that exact owner.
      }
    } else {
      currentUserProfile.value = null;
      isLoading.value = false;
      isSyncing.value = false;
      _lastFullSyncUid = null;
      _initialFinanceSyncGeneration++;
      _initialFinanceSyncUid = null;
      initialFinanceSyncState.value = InitialFinanceSyncState.idle;
    }
  }

  Future<void> _startProfileHydration(User user, int authGeneration) {
    final previousSignal = _profileHydrationChanged;
    _profileHydrationChanged = Completer<void>();
    _profileHydrationUid = user.uid;
    _profileHydrationGeneration = authGeneration;
    _profileHydrationFailed = false;
    final hydration = _loadOrCreateUserProfile(user, authGeneration);
    _profileHydration = hydration;
    previousSignal.complete();
    return hydration;
  }

  /// The async readiness boundary used by manual sync. A held profile read must
  /// finish with a durable matching profile before any financial sync begins.
  @visibleForTesting
  static Future<bool> waitForProfileReadiness({
    required Future<void> hydration,
    required String ownerUid,
    required bool Function() isCurrent,
    required UserProfile? Function() profile,
    int Function()? hydrationGeneration,
    Future<void> Function()? latestHydration,
    Future<void> Function()? hydrationReplacement,
    Duration timeout = const Duration(seconds: 45),
  }) async {
    final deadline = DateTime.now().add(timeout);
    var pending = hydration;
    while (true) {
      final generation = hydrationGeneration?.call();
      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) {
        throw TimeoutException('Profile verification timed out.', timeout);
      }
      try {
        // The old SDK read can remain unresolved after a same-owner refresh.
        // Observe both futures so replacement wakes this tap immediately and
        // any eventual error from the superseded read remains handled.
        final readiness = hydrationReplacement == null
            ? pending
            : Future.any<void>([pending, hydrationReplacement()]);
        await readiness.timeout(remaining);
      } catch (_) {
        if (!isCurrent()) return false;
        if (latestHydration != null &&
            generation != hydrationGeneration?.call()) {
          pending = latestHydration();
          continue;
        }
        rethrow;
      }
      if (!isCurrent()) return false;
      if (latestHydration != null &&
          generation != hydrationGeneration?.call()) {
        pending = latestHydration();
        continue;
      }
      final loaded = profile();
      if (loaded == null ||
          loaded.firebaseUid != ownerUid ||
          loaded.isDeleted) {
        throw StateError('Your profile could not be verified. Retry sync.');
      }
      return true;
    }
  }

  /// Load existing user profile or create new one
  Future<void> _loadOrCreateUserProfile(User user, int authGeneration) async {
    final flow = FlowDiagnostics('profile.load');
    UserProfile? localProfile;
    try {
      isLoading.value = true;

      localProfile = await _getUserProfileFromDB(user.uid);
      flow.event('local_read');
      if (authGeneration != _authGeneration ||
          FirebaseController.to.firebaseUser.value?.uid != user.uid) {
        return;
      }
      if (localProfile != null) currentUserProfile.value = localProfile;

      UserProfile profile;
      if (user.isAnonymous) {
        profile = localProfile ?? UserProfile.fromFirebaseUser(user);
      } else {
        // An Auth display name may be empty. Never publish a newly generated
        // profile until the existing Firestore profile has been read.
        final remoteProfile =
            await _syncService.readUserProfileFromServer(user.uid);
        flow.event('remote_read');
        if (authGeneration != _authGeneration ||
            FirebaseController.to.firebaseUser.value?.uid != user.uid) {
          return;
        }
        localProfile = await _getUserProfileFromDB(user.uid);
        if (remoteProfile == null) {
          profile = localProfile ?? UserProfile.fromFirebaseUser(user);
          if (profile.name.trim().isEmpty) {
            profile = profile.copyWith(
              name: UserProfile.fromFirebaseUser(user).name,
              needsSync: true,
            );
          }
        } else {
          profile = remoteProfile;
          final remoteNameWasBlank = profile.name.trim().isEmpty;
          if (localProfile != null &&
              localProfile.needsSync &&
              (remoteNameWasBlank ||
                  localProfile.updatedAt.isAfter(profile.updatedAt))) {
            // Preserve an offline profile edit while adopting the cloud UUID.
            profile = profile.copyWith(
              name: localProfile.name.trim().isNotEmpty
                  ? localProfile.name
                  : (remoteNameWasBlank
                      ? UserProfile.fromFirebaseUser(user).name
                      : profile.name),
              income: localProfile.income,
              expenses: localProfile.expenses,
              photoUrl: localProfile.photoUrl,
              preferredCurrency: localProfile.preferredCurrency,
              themePreference: localProfile.themePreference,
              isDeleted: localProfile.isDeleted,
              updatedAt:
                  remoteNameWasBlank ? DateTime.now() : localProfile.updatedAt,
              needsSync: true,
            );
          } else if (remoteNameWasBlank) {
            profile = profile.copyWith(
              name: localProfile?.name.trim().isNotEmpty == true
                  ? localProfile!.name.trim()
                  : UserProfile.fromFirebaseUser(user).name,
              needsSync: true,
            );
          }
        }
      }

      profile = _updateProfileFromFirebaseUser(profile, user);
      FinanceOwnerGuard.instance.assertOwner(user.uid);
      if (user.isAnonymous) {
        await _saveUserProfileToDB(profile, bumpTimestamp: false);
      } else {
        await DBHelper.mInstance.saveRemoteUserProfile(profile);
      }

      if (authGeneration != _authGeneration ||
          FirebaseController.to.firebaseUser.value?.uid != user.uid) {
        return;
      }
      currentUserProfile.value = profile;
      currentUserProfile.update((current) {
        current?.photoUrl = profile.photoUrl;
      });
      flow.event('ready');

      // Also do a one-time two-way sync for signed-in users so data is available across devices.
      _scheduleFullDataSyncIfNeeded(profile);
    } catch (e, stackTrace) {
      flow.event('failed', error: e, stackTrace: stackTrace);
      if (authGeneration == _authGeneration &&
          FirebaseController.to.firebaseUser.value?.uid == user.uid) {
        _profileHydrationFailed = true;
        if (!user.isAnonymous && _initialFinanceSyncUid == user.uid) {
          initialFinanceSyncState.value = InitialFinanceSyncState.failed;
        }
        // Existing records remain usable while a background server read is
        // unavailable. Keep the failed-sync state and never hide auth, owner,
        // permission or first-setup failures behind a cached profile.
        if (e is FirebaseException &&
            e.plugin == 'cloud_firestore' &&
            (e.code == 'unavailable' || e.code == 'deadline-exceeded') &&
            localProfile != null &&
            !localProfile.isDeleted &&
            localProfile.firebaseUid == user.uid &&
            FinanceOwnerGuard.instance.isActiveFor(user.uid)) {
          flow.event('local_ready_sync_unavailable');
          rethrow;
        }
        if (_manualSyncUid != user.uid ||
            _manualSyncEpoch != FinanceOwnerGuard.instance.sessionEpoch) {
          CommonUtils.showCommonDialog(
            'Error',
            'Could not refresh your profile. Check your connection and try again.',
          );
        }
      }
      rethrow;
    } finally {
      if (authGeneration == _authGeneration) isLoading.value = false;
    }
  }

  void _markInitialFinanceSyncPending(String uid) {
    if (_initialFinanceSyncUid == uid &&
        initialFinanceSyncState.value == InitialFinanceSyncState.pending) {
      return;
    }
    _initialFinanceSyncUid = uid;
    _downloadedFinanceGeneration.value = -1;
    _initialFinanceSyncGeneration++;
    initialFinanceSyncState.value = InitialFinanceSyncState.pending;
  }

  void _scheduleFullDataSyncIfNeeded(UserProfile profile) {
    if (profile.isAnonymous ||
        !FinanceOwnerGuard.instance.isActiveFor(profile.firebaseUid)) {
      return;
    }

    final uid = profile.firebaseUid;
    if (_lastFullSyncUid == uid) return;
    _lastFullSyncUid = uid;
    // Detached from financial sync: an offline chat upload must not hold
    // dashboard readiness or the financial synchronization lease.
    unawaited(ConversationMemoryService().replayPendingTranscriptOnStartup());
    _markInitialFinanceSyncPending(uid);
    final syncGeneration = _initialFinanceSyncGeneration;
    final ownerEpoch = FinanceOwnerGuard.instance.sessionEpoch;
    final flow = FlowDiagnostics('finance.initial_sync');

    late final Future<void> syncFuture;
    // Acquire before scheduling: sign-out must wait for the complete refresh,
    // not only the nested sync service's lease, before archiving this owner.
    syncFuture = FinanceOwnerGuard.instance
        .runOwned<void>(
            uid,
            () => Future<void>.microtask(() async {
                  var failed = false;
                  try {
                    isSyncing.value = true;
                    // Local mutations may have been queued immediately before the app was
                    // suspended. Push them before downloading an older remote snapshot.
                    if (Get.isRegistered<SyncOutboxService>()) {
                      await SyncOutboxService.to.drainBeforePull();
                    }
                    flow.event('outbox_drained');
                    await _syncService.syncTwoWay(
                      onDownloaded: !kIsWeb
                          ? null
                          : () async {
                              bool isCurrentSync() =>
                                  !FinanceOwnerGuard.instance.isTransitioning &&
                                  FinanceOwnerGuard.instance.isActiveFor(uid) &&
                                  FinanceOwnerGuard.instance.sessionEpoch ==
                                      ownerEpoch &&
                                  FirebaseController
                                          .to.firebaseUser.value?.uid ==
                                      uid &&
                                  _initialFinanceSyncUid == uid &&
                                  _initialFinanceSyncGeneration ==
                                      syncGeneration;
                              if (!isCurrentSync()) return;
                              try {
                                await _refreshFinanceControllers(
                                    ownerUid: uid,
                                    ownerEpoch: ownerEpoch,
                                    syncGeneration: syncGeneration,
                                    settleInitialSync: false);
                                if (isCurrentSync()) {
                                  _downloadedFinanceGeneration.value =
                                      syncGeneration;
                                }
                                flow.event('downloaded_records_refreshed');
                              } catch (error, stackTrace) {
                                // A presentation failure must not suppress the
                                // required upload or its final refresh/recovery.
                                flow.event('downloaded_refresh_failed',
                                    error: error, stackTrace: stackTrace);
                              }
                            },
                    );
                    flow.event('remote_sync_completed');
                    await _refreshFinanceControllers(
                        ownerUid: uid,
                        ownerEpoch: ownerEpoch,
                        syncGeneration: syncGeneration,
                        settleInitialSync: false);
                    flow.event('controllers_refreshed');
                    final refreshedProfile = await _getUserProfileFromDB(uid);
                    if (refreshedProfile != null &&
                        FirebaseController.to.firebaseUser.value?.uid == uid) {
                      currentUserProfile.value = refreshedProfile;
                      currentUserProfile.update((current) {
                        current?.photoUrl = refreshedProfile.photoUrl;
                      });
                    }
                  } catch (e, stackTrace) {
                    flow.event('failed', error: e, stackTrace: stackTrace);
                    failed = true;
                    debugPrint('Background two-way sync failed: $e');
                    if (kDebugMode) {
                      debugPrintStack(
                          label: 'Background two-way sync failure stack',
                          stackTrace: stackTrace);
                    }
                  } finally {
                    if (FirebaseController.to.firebaseUser.value?.uid == uid &&
                        FinanceOwnerGuard.instance.isActiveFor(uid) &&
                        FinanceOwnerGuard.instance.sessionEpoch == ownerEpoch) {
                      // Startup and manual sync can share profile readiness.
                      // Only the matching manual operation may finish its own
                      // loading feedback; an old owner cannot clear a new one.
                      isSyncing.value = _manualSyncToken != null &&
                          _manualSyncUid == uid &&
                          _manualSyncEpoch == ownerEpoch;
                    }
                    flow.event('settled');
                    if (_initialFinanceSyncUid == uid &&
                        _initialFinanceSyncGeneration == syncGeneration &&
                        FirebaseController.to.firebaseUser.value?.uid == uid) {
                      initialFinanceSyncState.value = failed
                          ? InitialFinanceSyncState.failed
                          : InitialFinanceSyncState.idle;
                    }
                  }
                }))
        .whenComplete(() {
      if (identical(_activeFullDataSync, syncFuture)) {
        _activeFullDataSync = null;
      }
    });
    _activeFullDataSync = syncFuture;
  }

  Future<void> retryInitialFinanceSync() async {
    final user = FirebaseController.to.firebaseUser.value;
    if (user == null ||
        user.isAnonymous ||
        initialFinanceSyncState.value == InitialFinanceSyncState.pending) {
      return;
    }
    final profile = currentUserProfile.value;
    if (profile == null || profile.firebaseUid != user.uid) {
      await _handleAuthStateChange(user);
      return;
    }
    _lastFullSyncUid = null;
    _scheduleFullDataSyncIfNeeded(profile);
    await _activeFullDataSync;
  }

  /// Get user profile from local database
  Future<UserProfile?> _getUserProfileFromDB(String firebaseUid) async {
    return DBHelper.mInstance.getUserProfileByFirebaseUid(firebaseUid);
  }

  /// Save user profile to local database
  Future<void> _saveUserProfileToDB(UserProfile profile,
      {bool bumpTimestamp = true}) async {
    await DBHelper.mInstance
        .saveUserProfile(profile, bumpTimestamp: bumpTimestamp);
  }

  /// Update profile with latest Firebase user data
  UserProfile _updateProfileFromFirebaseUser(UserProfile profile, User user) {
    return profile.copyWith(
      name: profile.name.trim().isNotEmpty
          ? profile.name
          : UserProfile.fromFirebaseUser(user).name,
      email: user.email ?? profile.email,
      photoUrl: ProfilePhotoService.isCustomPhoto(profile.photoUrl, user.uid)
          ? profile.photoUrl
          : user.photoURL ?? profile.photoUrl,
      isAnonymous: user.isAnonymous,
      linkedProviders:
          user.providerData.map((info) => info.providerId).toList(),
      lastSignInAt: user.metadata.lastSignInTime ?? DateTime.now(),
      updatedAt: profile.updatedAt,
      needsSync: profile.needsSync,
    );
  }

  /// Sync profile with Firebase
  Future<void> _syncWithFirebase(UserProfile profile) async {
    if (profile.isAnonymous) return; // Don't sync anonymous users

    try {
      isSyncing.value = true;
      await _syncService.syncUserProfile(profile);
    } catch (e) {
      debugPrint('Failed to sync user profile: $e');
      rethrow;
    } finally {
      isSyncing.value = false;
    }
  }

  /// Update user profile
  final isUpdatingPhoto = false.obs;
  bool get canChangeProfilePhoto =>
      ProfilePhotoService.enabled && isLoggedIn && !isAnonymous;

  Future<void> changeProfilePhoto() async {
    final uid = currentUserProfile.value?.firebaseUid;
    final generation = _authGeneration;
    if (!canChangeProfilePhoto ||
        uid == null ||
        isLoading.value ||
        isUpdatingPhoto.value) return;
    isUpdatingPhoto.value = true;
    final photoFlow = FlowDiagnostics('profile.photo_update');
    try {
      final bytes = await ProfilePhotoService.pickPhoto();
      if (bytes == null || generation != _authGeneration) return;
      photoFlow.event('image_prepared');
      await FinanceOwnerGuard.instance.runOwned(uid, () async {
        photoFlow.event('upload_started');
        final url = await ProfilePhotoService.upload(uid, bytes);
        photoFlow.event('upload_finished');
        if (generation != _authGeneration ||
            currentUserProfile.value?.firebaseUid != uid) return;
        final profile = currentUserProfile.value!;
        final saved = await updateUserProfile(profile.copyWith(photoUrl: url));
        if (saved &&
            generation == _authGeneration &&
            currentUserProfile.value?.firebaseUid == uid) {
          // Profiles compare by owner ID. Publish the changed photo explicitly
          // so the open sheet updates without a reload or an identity change.
          currentUserProfile.update((current) {
            current?.photoUrl = url;
          });
        }
        photoFlow.event('profile_save_finished');
      });
    } catch (error, stack) {
      photoFlow.event('failed', error: error, stackTrace: stack);
      if (generation == _authGeneration) {
        CommonUtils.showCommonDialog('Photo update failed',
            'Could not finish updating your photo. Check your connection and choose a JPG, PNG or WebP under 5 MB.');
      }
    } finally {
      isUpdatingPhoto.value = false;
    }
  }

  Future<bool> updateUserProfile(UserProfile updatedProfile) async {
    if (isLoading.value) {
      CommonUtils.showCommonDialog(
        'Please wait',
        'Your profile is still loading. Try again shortly.',
      );
      return false;
    }
    var savedLocally = false;
    try {
      await _saveUserProfileToDB(updatedProfile);
      savedLocally = true;
      currentUserProfile.value = updatedProfile;

      // Sync with Firebase
      await _syncWithFirebase(updatedProfile);

      CommonUtils.showCommonToast('Success', 'Profile updated successfully');
      return true;
    } catch (e) {
      CommonUtils.showCommonDialog(
        'Error',
        savedLocally
            ? 'Profile saved on this device, but cloud sync failed. Retry sync when connected.'
            : 'Failed to update profile: $e',
      );
      return savedLocally;
    }
  }

  /// Update user theme preference
  Future<void> updateThemePreference(ThemeMode themeMode) async {
    final profile = currentUserProfile.value;
    if (profile != null) {
      final updatedProfile = profile.copyWith(themePreference: themeMode);
      final savedLocally = await updateUserProfile(updatedProfile);

      // Update app theme
      if (savedLocally) Get.changeThemeMode(themeMode);
    }
  }

  /// Update user currency preference
  Future<void> updateCurrencyPreference(String currency) async {
    final profile = currentUserProfile.value;
    if (profile != null) {
      final updatedProfile = profile.copyWith(preferredCurrency: currency);
      await updateUserProfile(updatedProfile);
    }
  }

  /// Link account with provider (Google/Apple)
  Future<void> linkWithProvider(String provider) async {
    try {
      if (provider == 'google') {
        await FirebaseController.to.signInWithGoogle();
      } else if (provider == 'apple') {
        await FirebaseController.to.signInWithApple();
      }

      CommonUtils.showCommonToast('Success', 'Account linked successfully');
    } catch (e) {
      CommonUtils.showCommonDialog('Error', 'Failed to link account: $e');
    }
  }

  /// Sign out user
  Future<void> signOut() async {
    if (isLoading.value) {
      CommonUtils.showCommonDialog(
        'Please wait',
        'Your profile is still loading. Try again shortly.',
      );
      return;
    }
    try {
      final profile = currentUserProfile.value;
      final signingOutUid = FirebaseAuth.instance.currentUser?.uid;
      await FirebaseController.to.signOut(
        beforeArchive: () async {
          // The owner guard has stopped new finance writes and waited for every
          // existing lease. Finish the cloud upload while old Auth is valid.
          final user = FirebaseAuth.instance.currentUser;
          if (user == null || user.isAnonymous) return;
          FinanceOwnerGuard.instance.assertOwner(user.uid);
          if (FirebaseController.to.firebaseUser.value?.uid != user.uid) {
            throw StateError('Signed-in finance identity is not settled.');
          }
          isSyncing.value = true;
          final activeFullDataSync = _activeFullDataSync;
          if (activeFullDataSync != null) await activeFullDataSync;
          if (Get.isRegistered<SyncOutboxService>()) {
            await SyncOutboxService.to.drainBeforePull();
          }
          await _syncService.syncAllData();
          if (Get.isRegistered<SyncOutboxService>()) {
            await SyncOutboxService.to.drainAndRequireEmpty();
          }
        },
        beforeCredentialChange: () async {
          if (signingOutUid == null ||
              !Get.isRegistered<ConversationListController>()) {
            return;
          }
          await ConversationListController.to
              .stopListeningForAuthTransition(signingOutUid);
        },
      );
      // The Auth operation archives the old owner's full local dataset and
      // clears the shared boxes before it publishes the signed-out identity.
      await FormDraftStore.instance.clearAll(
        profile?.firebaseUid ?? FormDraftStore.currentProfileKey(),
      );
      _lastFullSyncUid = null;
      currentUserProfile.value = null;
      _initialFinanceSyncGeneration++;
      _initialFinanceSyncUid = null;
      initialFinanceSyncState.value = InitialFinanceSyncState.idle;

      if (Get.isRegistered<AccountController>()) {
        await AccountController.to.fetchAccounts();
      }
      if (Get.isRegistered<TransactionController>()) {
        await TransactionController.to.fetchTransactions();
      }
      if (Get.isRegistered<GoalController>()) {
        await GoalController.to.fetchGoals();
      }
      await _reconcileGoalReminders();

      Get.offAllNamed('/auth');
      CommonUtils.showCommonToast('Success', 'Signed out successfully');
    } catch (e) {
      CommonUtils.showCommonDialog('Error', 'Failed to sign out: $e');
    } finally {
      isSyncing.value = false;
    }
  }

  /// Delete user account
  Future<void> retryPendingDeletion() async {
    final guard = FinanceOwnerGuard.instance;
    if (!guard.hasPendingDeletionRequest && !guard.hasPendingAcceptedDeletion) {
      return; // A stale recovery button can never begin a new deletion.
    }
    await deleteAccount();
  }

  Future<void> deleteAccount() async {
    if (isDeletingAccount.value || isLoading.value || isSyncing.value) {
      CommonUtils.showCommonDialog(
        'Please wait',
        'Your profile is still loading. Try again shortly.',
      );
      return;
    }
    isSyncing.value = true;
    isDeletingAccount.value = true;
    final ownerGuard = FinanceOwnerGuard.instance;
    final uid = ownerGuard.acceptedDeletionUid ??
        ownerGuard.pendingDeletionRequest?.uid ??
        FirebaseAuth.instance.currentUser?.uid;
    try {
      if (uid == null) {
        throw StateError('Sign in before deleting your account.');
      }
      final activeSync = _activeFullDataSync;
      if (!ownerGuard.hasPendingAcceptedDeletion &&
          !ownerGuard.hasPendingDeletionRequest &&
          activeSync != null) {
        await activeSync;
      }
      await FirebaseController.to.deleteAccount(
        expectedUid: uid,
        beforeCredentialChange: () async {
          if (Get.isRegistered<ConversationListController>()) {
            await ConversationListController.to
                .stopListeningForAuthTransition(uid);
          }
        },
      );
      await FormDraftStore.instance.clearAll(uid);
      try {
        await GoalXKeyValueStore().remove('saathi_pending_requests_v1_$uid');
      } catch (_) {
        // Local storage may not be mounted in isolated unit tests.
      }
      if (FirebaseAuth.instance.currentUser == null) {
        currentUserProfile.value = null;
        _lastFullSyncUid = null;
        _initialFinanceSyncGeneration++;
        _initialFinanceSyncUid = null;
        initialFinanceSyncState.value = InitialFinanceSyncState.idle;
      }
      await _reconcileGoalReminders();
      if (FirebaseAuth.instance.currentUser == null) Get.offAllNamed('/auth');
      CommonUtils.showCommonDialog(
          'Deletion requested',
          'The account you selected is blocked and cloud erasure is normally completed '
              'within 24 hours. Exported backups and copies on other devices remain '
              'under your control. Contact support if you need confirmation.');
    } catch (e) {
      final accepted = uid != null && ownerGuard.deletionBlockedFor(uid);
      final uncertain =
          uid != null && ownerGuard.pendingDeletionRequest?.uid == uid;
      final message = accepted
          ? ownerGuard.hasPendingAcceptedDeletion
              ? 'Your deletion request was accepted. Local cleanup did not '
                  'finish. Keep GoalX open and try deleting again to finish cleanup.'
              : 'Your deletion request was accepted, but some local cleanup '
                  'could not finish. Contact support before using this device '
                  'with another account.'
          : uncertain
              ? 'Your deletion request could not be verified. Your local '
                  'records are locked while GoalX checks it. Retry to verify '
                  'the same request; no new deletion will be submitted.'
              : e is AccountDeletionCancelled || e is AccountDeletionUnavailable
                  ? e.toString()
                  : e is FirebaseFunctionsException
                      ? switch (e.code) {
                          'failed-precondition' =>
                            'Sign in again before deleting your account.',
                          'unavailable' =>
                            'Deletion could not be queued. Your local records were kept. '
                                'Please try again.',
                          'unauthenticated' =>
                            'Your identity could not be verified. Sign in again and retry.',
                          _ =>
                            'Deletion could not be confirmed. Please try again.',
                        }
                      : 'Deletion could not be confirmed. Please try again.';
      if (uncertain || ownerGuard.hasPendingAcceptedDeletion) {
        return; // The app-level gate supplies the only recovery action.
      }
      if (accepted && FirebaseAuth.instance.currentUser == null) {
        Get.offAllNamed('/auth');
      }
      CommonUtils.showCommonDialog(
          accepted
              ? 'Deletion requested'
              : uncertain
                  ? 'Deletion needs verification'
                  : 'Unable to delete account',
          message);
    } finally {
      isDeletingAccount.value = false;
      isSyncing.value = false;
    }
  }

  /// Manually sync all data with Firebase
  Future<void> syncAllDataWithFirebase() {
    final user = FirebaseController.to.firebaseUser.value;
    if (user == null || user.isAnonymous) {
      CommonUtils.showCommonDialog(
          'Sign in to sync', 'Sign in to save your records to the cloud.');
      return Future<void>.value();
    }
    final ownerEpoch = FinanceOwnerGuard.instance.sessionEpoch;
    final authGeneration = _authGeneration;
    if (_manualSync != null &&
        _manualSyncUid == user.uid &&
        _manualSyncEpoch == ownerEpoch) {
      return _manualSync!;
    }
    final token = Object();
    _manualSyncToken = token;
    _manualSyncUid = user.uid;
    _manualSyncEpoch = ownerEpoch;
    final future =
        _syncAfterProfileReady(user, ownerEpoch, authGeneration, token)
            .whenComplete(() {
      if (identical(_manualSyncToken, token)) {
        _manualSync = null;
        _manualSyncToken = null;
        _manualSyncUid = null;
        _manualSyncEpoch = null;
      }
    });
    _manualSync = future;
    return future;
  }

  bool _manualSyncIsCurrent(User user, int ownerEpoch, Object token) =>
      identical(_manualSyncToken, token) &&
      FirebaseController.to.firebaseUser.value?.uid == user.uid &&
      FirebaseAuth.instance.currentUser?.uid == user.uid &&
      FinanceOwnerGuard.instance.sessionEpoch == ownerEpoch &&
      FinanceOwnerGuard.instance.isActiveFor(user.uid);

  Future<void> _syncAfterProfileReady(
      User user, int ownerEpoch, int authGeneration, Object token) async {
    bool isCurrent() => _manualSyncIsCurrent(user, ownerEpoch, token);
    try {
      if (!isCurrent()) return;
      isSyncing.value = true;
      if (_profileHydrationUid != user.uid ||
          _profileHydrationGeneration != authGeneration ||
          (_profileHydrationFailed && !isLoading.value)) {
        _startProfileHydration(user, authGeneration);
      }
      final ready = await waitForProfileReadiness(
          hydration: _profileHydration!,
          ownerUid: user.uid,
          isCurrent: isCurrent,
          profile: () => currentUserProfile.value,
          hydrationGeneration: () => _authGeneration,
          latestHydration: () => _profileHydration!,
          hydrationReplacement: () => _profileHydrationChanged.future);
      if (!ready) return;
      // Hydration can start a new initial sync. Capture its current generation
      // now, before financial awaits, while retaining the original owner fence.
      final syncGeneration = _initialFinanceSyncGeneration;
      isSyncing.value = true;
      if (Get.isRegistered<SyncOutboxService>()) {
        await SyncOutboxService.to.drainBeforePull();
      }
      if (!isCurrent()) return;
      await _syncService.syncTwoWay();
      if (!isCurrent()) return;
      await _refreshFinanceControllers(
          ownerUid: user.uid,
          ownerEpoch: ownerEpoch,
          syncGeneration: syncGeneration);
      if (isCurrent()) {
        CommonUtils.showCommonToast('Success', 'Data synced successfully');
      }
    } catch (e) {
      if (!isCurrent()) return;
      if (e is FinancialOperationCloudConflict) {
        _showFinancialConflict(e);
      } else if (e is GoalUndoCloudConflict) {
        _showGoalUndoConflict(e);
      } else if (e is CloudDatasetReviewRequired) {
        _showCloudDatasetReview(e);
      } else if (e is LegacyFinanceReview) {
        _showLegacyFinanceReview(e);
      } else {
        CommonUtils.showCommonDialog('Sync Error', 'Failed to sync data: $e');
      }
    } finally {
      if (isCurrent()) isSyncing.value = false;
    }
  }

  void _showCloudDatasetReview(CloudDatasetReviewRequired review) {
    CommonUtils.showCommonFunDialog(
      'A restored backup is available',
      'This device has changes that have not synced. Loading the restored '
          'backup will keep those changes and your current records in a '
          'protected local archive. They will not be applied to the backup '
          'automatically.',
      textOk: 'Load restored backup',
      onCancel: () {},
      onConfirm: () async {
        final syncGeneration = _initialFinanceSyncGeneration;
        try {
          isSyncing.value = true;
          await _syncService.acceptCloudDatasetChange(review);
          await _syncService.syncTwoWay();
          await _refreshFinanceControllers(
              ownerUid: review.ownerUid,
              ownerEpoch: review.ownerEpoch,
              syncGeneration: syncGeneration);
          CommonUtils.showCommonToast('Backup loaded',
              'Your earlier local records and pending changes were preserved.');
        } catch (error) {
          CommonUtils.showCommonDialog('Unable to load backup',
              'Your local records were kept. Retry sync to review the latest backup.');
        } finally {
          isSyncing.value = false;
        }
      },
    );
  }

  void _showLegacyFinanceReview(LegacyFinanceReview review) {
    Get.dialog<void>(
        LegacyFinanceReviewDialog(
          review: review,
          onCancel: () => Get.back(),
          onChoice: (choice) async {
            final syncGeneration = _initialFinanceSyncGeneration;
            Get.back();
            try {
              isSyncing.value = true;
              await _syncService.resolveLegacyFinanceReview(review, choice);
              if (Get.isRegistered<SyncOutboxService>()) {
                await SyncOutboxService.to.drainBeforePull();
              }
              await _syncService.syncTwoWay();
              await _refreshFinanceControllers(
                  ownerUid: review.ownerUid,
                  ownerEpoch: review.ownerEpoch,
                  syncGeneration: syncGeneration);
              CommonUtils.showCommonToast('Records synced',
                  'Your selected records are saved. Earlier local records were preserved.');
            } catch (error) {
              CommonUtils.showCommonDialog(
                  'Sync needs attention',
                  'The selected sync could not finish. Your records remain '
                      'protected. Retry sync to continue.');
            } finally {
              isSyncing.value = false;
            }
          },
        ),
        barrierDismissible: false);
  }

  void _showGoalUndoConflict(GoalUndoCloudConflict conflict) {
    final title =
        (conflict.receipt['documents'] as List).first['restored']['title'];
    CommonUtils.showCommonFunDialog(
        'Resolve goal Undo',
        '“$title” changed on another device. Keep the saved cloud version? '
            'This replaces your local Undo for this goal and its cycles. '
            'Other goals, accounts and transactions stay unchanged.',
        textOk: 'Keep cloud version',
        onCancel: () {}, onConfirm: () async {
      if (isSyncing.value) return;
      isSyncing.value = true;
      final syncGeneration = _initialFinanceSyncGeneration;
      try {
        await _syncService.keepCloudGoalUndoVersion(conflict);
        await _syncService.syncTwoWay();
        await _refreshFinanceControllers(
            ownerUid: conflict.ownerUid,
            ownerEpoch: conflict.ownerEpoch,
            syncGeneration: syncGeneration);
        CommonUtils.showCommonToast('Success', 'Data synced successfully');
      } catch (e) {
        CommonUtils.showCommonDialog('Sync Error', 'Failed to sync data: $e');
      } finally {
        isSyncing.value = false;
      }
    });
  }

  void _showFinancialConflict(FinancialOperationCloudConflict conflict) {
    final count = conflict.pendingOperations.length;
    final name = conflict.pendingOperations.first['accountAfter']['name'];
    CommonUtils.showCommonFunDialog(
        'Resolve account sync',
        '“$name” changed on another device. Keeping the saved cloud version '
            'will discard $count pending local change${count == 1 ? '' : 's'} for '
            'this account and replace its local ledger with the cloud ledger. '
            'Cancel keeps your pending changes for review.',
        textOk: 'Keep cloud version',
        onCancel: () {}, onConfirm: () async {
      if (isSyncing.value) return;
      isSyncing.value = true;
      final syncGeneration = _initialFinanceSyncGeneration;
      try {
        await _syncService.keepCloudFinancialVersion(conflict);
        await _syncService.syncTwoWay();
        await _refreshFinanceControllers(
            ownerUid: conflict.ownerUid,
            ownerEpoch: conflict.ownerEpoch,
            syncGeneration: syncGeneration);
        CommonUtils.showCommonToast('Success', 'Data synced successfully');
      } catch (error) {
        CommonUtils.showCommonDialog(
            'Sync Error', 'Failed to sync data: $error');
      } finally {
        isSyncing.value = false;
      }
    });
  }

  /// Get user display name
  String get userDisplayName {
    return currentUserProfile.value?.displayName ?? 'Guest';
  }

  /// Get user initials for avatar
  String get userInitials {
    return currentUserProfile.value?.initials ?? 'G';
  }

  /// Get user photo URL
  String? get userPhotoUrl {
    return currentUserProfile.value?.photoUrl;
  }

  /// Get user email
  String? get userEmail {
    return currentUserProfile.value?.email;
  }

  /// Check if user is logged in
  bool get isLoggedIn {
    return FirebaseController.to.isLoggedIn;
  }

  /// Check if user is anonymous
  bool get isAnonymous {
    return currentUserProfile.value?.isAnonymous ?? true;
  }

  /// Check if user can link providers
  bool get canLinkProviders {
    return currentUserProfile.value?.canLinkProviders ?? false;
  }

  Future<void> _refreshFinanceControllers({
    required String ownerUid,
    required int ownerEpoch,
    required int syncGeneration,
    bool settleInitialSync = true,
  }) =>
      FinanceOwnerGuard.instance.runOwned(ownerUid, () async {
        if (FinanceOwnerGuard.instance.sessionEpoch != ownerEpoch) {
          throw StateError('This sync belongs to an earlier session.');
        }
        if (Get.isRegistered<AccountController>()) {
          await AccountController.to.fetchAccounts();
        }
        if (Get.isRegistered<TransactionController>()) {
          await TransactionController.to.fetchTransactions();
        }
        if (Get.isRegistered<GoalController>()) {
          await GoalController.to.fetchGoals();
        }
        await _reconcileGoalReminders();
        // A successful explicit sync resolves an earlier startup failure. Fence
        // this completion so an older refresh or another owner's session cannot
        // publish readiness, and invalidate any older background completion.
        if (settleInitialSync &&
            FirebaseController.to.firebaseUser.value?.uid == ownerUid &&
            FinanceOwnerGuard.instance.isActiveFor(ownerUid) &&
            FinanceOwnerGuard.instance.sessionEpoch == ownerEpoch &&
            _initialFinanceSyncUid == ownerUid &&
            _initialFinanceSyncGeneration == syncGeneration) {
          _initialFinanceSyncGeneration++;
          initialFinanceSyncState.value = InitialFinanceSyncState.idle;
        }
      });

  Future<void> _reconcileGoalReminders() async {
    if (!Get.isRegistered<NotificationService>()) return;
    try {
      await NotificationService.to.rescheduleAllGoalReminders();
    } catch (e) {
      CommonUtils.printLog(
        'Goal reminder reconciliation failed after local data refresh: $e',
      );
    }
  }

  /// Get theme preference
  ThemeMode get themePreference {
    return currentUserProfile.value?.themePreference ?? ThemeMode.system;
  }

  /// Get currency preference
  String get currencyPreference {
    return currentUserProfile.value?.preferredCurrency ?? 'USD';
  }
}

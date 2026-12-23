import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/controllers/transaction_controller.dart';
import 'package:goal_x/controllers/user_profile_controller.dart';
import 'package:goal_x/widgets/goal_progress_readiness.dart';

// Isolated presentation states; these do not stand in for Firebase acceptance.
class PresentationProfile extends UserProfileController {
  InitialFinanceSyncState presentation = InitialFinanceSyncState.pending;
  @override
  InitialFinanceSyncState get initialFinancePresentationState => presentation;
  // This presentation-only test deliberately does not initialize Firebase.
  @override
  // ignore: must_call_super
  void onInit() {}
  @override
  void onClose() {}
}

class PresentationTransactions extends TransactionController {
  // Storage behavior is covered by transaction_load_readiness_test.dart.
  @override
  // ignore: must_call_super
  void onInit() {}
  @override
  void onClose() {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() => Get.reset());

  test('complete download displays progress without settling upload admission', () {
    final profile = Get.put<UserProfileController>(PresentationProfile())
        as PresentationProfile;
    final transactions = Get.put<TransactionController>(PresentationTransactions());
    profile.initialFinanceSyncState.value = InitialFinanceSyncState.pending;
    transactions.loadState.value = TransactionLoadState.ready;
    expect(GoalProgressReadiness.forGoal('goal').isPending, isTrue);

    profile.presentation = InitialFinanceSyncState.idle;
    expect(GoalProgressReadiness.forGoal('goal').needsQualification, isFalse);
    expect(profile.initialFinanceSyncState.value, InitialFinanceSyncState.pending);

    transactions.loadState.value = TransactionLoadState.unavailable;
    expect(GoalProgressReadiness.forGoal('goal').isUnavailable, isTrue);
    transactions.loadState.value = TransactionLoadState.loading;
    expect(GoalProgressReadiness.forGoal('goal').isPending, isTrue);

    transactions.loadState.value = TransactionLoadState.ready;
    profile.presentation = InitialFinanceSyncState.failed;
    expect(GoalProgressReadiness.forGoal('goal').isUnavailable, isTrue);
    profile.presentation = InitialFinanceSyncState.pending;
    expect(GoalProgressReadiness.forGoal('goal').isPending, isTrue);
  });
}

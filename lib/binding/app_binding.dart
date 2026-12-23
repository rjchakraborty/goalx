import 'package:get/get.dart';
import 'package:goal_x/controllers/account_controller.dart';
import 'package:goal_x/controllers/archived_controller.dart';
import 'package:goal_x/controllers/home_controller.dart';
import 'package:goal_x/controllers/goal_controller.dart';
import 'package:goal_x/controllers/transaction_controller.dart';
import 'package:goal_x/controllers/user_profile_controller.dart';
import 'package:goal_x/firebase/firebase_controller.dart';
import 'package:goal_x/modules/ai_chatbot/controllers/conversation_list_controller.dart';
import 'package:goal_x/modules/billing/controllers/credit_controller.dart';
import 'package:goal_x/services/app_refresh_service.dart';
import 'package:goal_x/services/intent_handler_service.dart';
import 'package:goal_x/services/notification_service.dart';
import 'package:goal_x/services/ledger_service.dart';
import 'package:goal_x/services/sync_outbox_service.dart';
import 'package:goal_x/services/recurring_goal_service.dart';
import 'package:goal_x/utils/common_utils.dart';

class AppBinding extends Bindings {
  @override
  void dependencies() {
    if (!Get.isRegistered<FirebaseController>()) {
      Get.put<FirebaseController>(FirebaseController(), permanent: true);
    }
    if (!Get.isRegistered<IntentHandlerService>()) {
      Get.put<IntentHandlerService>(IntentHandlerService(), permanent: true);
    }
    if (!Get.isRegistered<AppRefreshService>()) {
      Get.put<AppRefreshService>(AppRefreshService(), permanent: true);
    }
    if (!Get.isRegistered<NotificationService>()) {
      Get.put<NotificationService>(NotificationService(), permanent: true);
    }
    if (!Get.isRegistered<LedgerService>()) {
      Get.put<LedgerService>(LedgerService(), permanent: true);
    }
    if (!Get.isRegistered<SyncOutboxService>()) {
      Get.put<SyncOutboxService>(SyncOutboxService(), permanent: true);
    }
    if (!Get.isRegistered<RecurringGoalService>()) {
      Get.put<RecurringGoalService>(RecurringGoalService(), permanent: true);
    }
    Future.microtask(() async {
      try {
        await LedgerService.to.recoverPendingMutations();
      } catch (error) {
        CommonUtils.printLog(
          'Ledger recovery will retry before the next financial action: $error',
        );
      }
    });

    if (!Get.isRegistered<UserProfileController>()) {
      Get.put<UserProfileController>(UserProfileController(), permanent: true);
    }
    if (!Get.isRegistered<CreditController>()) {
      Get.put<CreditController>(
        CreditController(autoFetchOnInit: false),
        permanent: true,
      );
    }
    if (!Get.isRegistered<ConversationListController>()) {
      Get.put<ConversationListController>(ConversationListController(),
          permanent: true);
    }

    if (!Get.isRegistered<HomeController>()) {
      // Dashboard subscriptions must survive removal of the startup route.
      Get.put<HomeController>(HomeController(), permanent: true);
    }
    if (!Get.isRegistered<GoalController>()) {
      Get.put<GoalController>(GoalController(), permanent: true);
    }
    if (!Get.isRegistered<ArchivedController>()) {
      Get.lazyPut<ArchivedController>(() => ArchivedController(), fenix: true);
    }
    if (!Get.isRegistered<AccountController>()) {
      // Accounts are shared financial state used by the home stack, creation
      // routes, ledger, search, and sync. Route-owned fenix recreation can
      // leave a covered AccountsScreen observing a disposed instance while a
      // mutation updates a new one, so retain one controller for the session.
      Get.put<AccountController>(AccountController(), permanent: true);
    }
    if (!Get.isRegistered<TransactionController>()) {
      // History, Dashboard, ledger, and sync share this stream for the session.
      // Recreating it with a route leaves mounted views on the previous stream.
      Get.put<TransactionController>(TransactionController(), permanent: true);
    }
  }
}

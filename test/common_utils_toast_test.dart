import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/utils/common_utils.dart';
import 'package:goal_x/widgets/app_message_host.dart';

void main() {
  tearDown(() {
    AppMessageController.instance.reset();
    Get.reset();
  });

  testWidgets('toast remains safe when its originating route is replaced',
      (tester) async {
    await tester.pumpWidget(
      GetMaterialApp(
        builder: (context, child) => AppMessageHost(
          child: child ?? const SizedBox.shrink(),
        ),
        initialRoute: '/',
        getPages: [
          GetPage(
            name: '/',
            page: () => const Scaffold(body: Text('Home')),
          ),
          GetPage(
            name: '/auth',
            page: () => const Scaffold(body: Text('Auth')),
          ),
        ],
      ),
    );

    Get.offAllNamed('/auth');
    CommonUtils.showCommonToast('Success', 'Signed out successfully');

    await tester.pumpAndSettle();

    expect(find.text('Auth'), findsOneWidget);
    expect(find.text('Success'), findsWidgets);
    expect(find.text('Signed out successfully'), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}

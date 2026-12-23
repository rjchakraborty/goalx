// ignore_for_file: constant_identifier_names

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:goal_x/data/local/hive/hive_initializer.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:path_provider/path_provider.dart';
import 'package:universal_io/io.dart';
import 'package:goal_x/widgets/app_message_host.dart';

extension StringCasingExtension on String {
  String toCapitalized() =>
      length > 0 ? '${this[0].toUpperCase()}${substring(1).toLowerCase()}' : '';

  String toTitleCase() => replaceAll(RegExp(' +'), ' ')
      .split(' ')
      .map((str) => str.toCapitalized())
      .join(' ');

  bool equalsIgnoreCase(String? string2) =>
      CommonUtils.checkIfNotNull(trim()) && CommonUtils.checkIfNotNull(string2)
          ? toLowerCase() == string2!.toLowerCase()
          : false;
}

class VersionCode {
  String code = 'Powered by Guni';

  VersionCode(this.code);
}

class LocalTimeZone {
  String timezone = 'Australia/Sydney';

  LocalTimeZone(this.timezone);
}

class CommonUtils {
  static const int MIN_IMAGE_HEIGHT = 700;
  static const int MIN_IMAGE_WIDTH = 300;
  static const int IMAGE_QUALITY = 75;

  // to refer to bar.png under your package's asset/foo/ directory, use
  // "file:///android_asset/foo/bar.png".
  static const String ASSET_BASE = "file:///android_asset/";

  // to refer to bar.png under your package's res/drawable/ directory, use
  // "file:///android_res/drawable/bar.png". Use "drawable" to refer to
  // "drawable-hdpi" directory as well.
  static const String RESOURCE_BASE = "file:///android_res/";
  static const String FILE_BASE = "file:";
  static const String PROXY_BASE = "file:///cookieless_proxy/";
  static const String CONTENT_BASE = "content:";
  static const String CONTENT_DOMAIN = "www.";

  static bool _hiveInitialized = false;

  static Future<void> createStore() async {
    if (_hiveInitialized) {
      return;
    }
    await HiveInitializer.instance.init();
    _hiveInitialized = true;
  }

  static String convertToTitleCase(String? text) {
    if (checkIfNotNull(text)) {
      if (text!.length <= 1) {
        return text.toUpperCase();
      }

      // Split string into multiple words
      final List<String> words = text.split(' ');

      // Capitalize first letter of each words
      final capitalizedWords = words.map((word) {
        if (word.trim().isNotEmpty) {
          final String firstLetter = word.trim().substring(0, 1).toUpperCase();
          final String remainingLetters =
              word.trim().substring(1).toLowerCase();

          return '$firstLetter$remainingLetters';
        }
        return '';
      });

      // Join/Merge all words back to one String
      return capitalizedWords.join(' ');
    }
    return '';
  }

  static bool checkIfNotNull(String? value) {
    return value != null &&
        value.isNotEmpty &&
        value.trim() != "null" &&
        value.trim() != "";
  }

  static bool checkIfBlank(String? value) {
    return value != null && value.isNotEmpty && value.trim() != "";
  }

  static bool checkIfURL(String? value) {
    if (checkIfNotNull(value)) {
      RegExp hexColor = RegExp(
          r"^(?:http(s)?://)?[\w.-]+(?:\.[\w.-]+)+[\w\-._~:/?#[\]@!$&'()*+,;=.]+");
      return hexColor.hasMatch(value!);
    }

    return false;
  }

  static bool validateLength(String? oldText, String? newText, int limit) {
    int newLength = 0;
    int currentLength = 0;

    if (checkIfNotNull(oldText)) {
      currentLength = oldText!.length;
    }

    if (checkIfNotNull(newText)) {
      newLength = newText!.length;
    }

    if ((newLength + currentLength) > limit) {
      return false;
    }

    return true;
  }

  static int getInt(String? value) {
    if (checkIfNotNull(value)) {
      try {
        var intVal = int.parse(value!);
        return intVal;
      } on FormatException {
        return 0;
      }
    }
    return 0;
  }

  static double getDouble(String? value) {
    if (checkIfNotNull(value)) {
      try {
        var doubleVal = double.parse(value!);
        return doubleVal;
      } on FormatException {
        return 0.0;
      }
    }
    return 0.0;
  }

  static String format(double n) {
    return n.toStringAsFixed(n.truncateToDouble() == n ? 0 : 2);
  }

  static showCommonDialog(String? title, String? message) {
    if (CommonUtils.checkIfNotNull(title) &&
        CommonUtils.checkIfNotNull(message)) {
      Get.defaultDialog(
        title: title ?? 'Info',
        middleText: message ?? "",
        textCancel: "OK",
        onCancel: () {},
        confirmTextColor: Colors.white,
        cancelTextColor: Get.theme.colorScheme.onSurface,
        titlePadding: EdgeInsets.all(15),
        contentPadding: EdgeInsets.all(15),
      );
    }
  }

  static showCommonFunDialog(String? title, String? message,
      {String textOk = "Ok",
      String textCancel = "Cancel",
      Function()? onConfirm,
      Function()? onCancel}) {
    if (CommonUtils.checkIfNotNull(title) &&
        CommonUtils.checkIfNotNull(message)) {
      Get.defaultDialog(
        title: title ?? 'Info',
        middleText: message ?? "",
        textConfirm: (onConfirm != null) ? textOk : null,
        onConfirm: (onConfirm != null)
            ? () {
                Get.back();
                Future.delayed(Duration(milliseconds: 100), () {
                  onConfirm();
                });
              }
            : null,
        textCancel: (onCancel != null) ? textCancel : null,
        onCancel: (onCancel != null)
            ? () {
                Get.back();
                Future.delayed(Duration(milliseconds: 100), () {
                  onCancel();
                });
              }
            : null,
        buttonColor: Get.theme.colorScheme.primary,
        confirmTextColor: Get.theme.colorScheme.onPrimary,
        cancelTextColor: Get.theme.colorScheme.onSurface,
        titlePadding: EdgeInsets.all(15),
        contentPadding: EdgeInsets.all(15),
      );
    }
  }

  static void showCommonToast(
    String? title,
    String? message, {
    Duration? duration,
    AppMessageType? type,
    String? actionLabel,
    FutureOr<void> Function()? onAction,
  }) {
    if (CommonUtils.checkIfNotNull(title) &&
        CommonUtils.checkIfNotNull(message)) {
      AppMessageController.instance.show(
        title!,
        message!,
        type: type,
        duration: duration ?? const Duration(seconds: 4),
        actionLabel: actionLabel,
        onAction: onAction,
      );
    }
  }

  static String humanReadableByteCount(int bytes) {
    int unit = 1024;
    if (bytes < unit) return "$bytes B";
    int exp = log(bytes) ~/ log(unit);
    String pre = ("KMGTPE")[exp - 1];
    double value = bytes / pow(unit, exp);
    String finalValue = format(value);
    return '$finalValue ${pre}B';
  }

  static String getInititals(String? name) {
    if (checkIfNotNull(name)) {
      name = name!.trim();
      var nameSplits = name.split(' ');
      String initials = '';
      if (nameSplits.isNotEmpty && nameSplits[0].isNotEmpty) {
        initials = nameSplits[0][0];
        if (nameSplits.length > 1 && nameSplits[1].isNotEmpty) {
          initials += nameSplits[1][0];
          if (nameSplits.length > 2 && nameSplits[2].isNotEmpty) {
            initials += nameSplits[2][0];
          }
        }
      }
      return initials.trim().toUpperCase();
    }
    return '?';
  }

  static String getImageName() {
    final epoch = DateTime.now().millisecondsSinceEpoch;
    return '${epoch}_goal_x_img.png';
  }

  static Future<Image> imageFromBase64String(String base64String) async {
    Uint8List value = await dataFromBase64String(base64String);
    return Image.memory(value);
  }

  static Future<Uint8List> dataFromBase64String(String base64String) async {
    if (CommonUtils.checkIfNotNull(base64String)) {
      return base64Decode(base64String);
    }
    Uint8List data =
        (await rootBundle.load('assets/images/logo.png')).buffer.asUint8List();
    return data;
  }

  static String base64String(Uint8List data) {
    if (data.isNotEmpty) {
      return base64Encode(data);
    }
    return '';
  }

  static Future<File> writeToFile(ByteData data, String name) async {
    if (kIsWeb) {
      throw UnsupportedError('Direct file writes are not supported on web.');
    }
    final buffer = data.buffer;
    Directory tempDir = await getTemporaryDirectory();

    String tempPath = tempDir.path;
    var filePath = '$tempPath/$name';
    return File(filePath).writeAsBytes(
        buffer.asUint8List(data.offsetInBytes, data.lengthInBytes));
  }

  static bool equalsIgnoreCase(String? string1, String? string2) {
    if (checkIfNotNull(string1) && checkIfNotNull(string2)) {
      return string1!.toLowerCase() == string2!.toLowerCase();
    }
    return false;
  }

  static String getFormattedValue(String? value) {
    if (checkIfNotNull(value)) {
      var doubleVl = double.parse(value!);
      return doubleVl.toStringAsFixed(2);
    }
    return '0.0';
  }

  static String getStringFormattedValue(double? value) {
    if (value != null) {
      try {
        var stringVal = value.toStringAsFixed(2);
        return stringVal;
      } on Exception {
        return '0.0';
      }
    }
    return '0.0';
  }

  static String getDoubleToString(double? value) {
    try {
      var stringVal = value.toString();
      return stringVal;
    } on Exception {
      return '';
    }
  }

  static String getIntToString(int? value) {
    try {
      var stringVal = value.toString();
      return stringVal;
    } on Exception {
      return '';
    }
  }

  static int getStringToInt(String? value) {
    try {
      if (CommonUtils.checkIfNotNull(value)) {
        var intVal = int.parse(value!);
        return intVal;
      }
    } on Exception {
      return -1;
    }
    return -1;
  }

  static double getStringToDouble(String? value) {
    try {
      if (CommonUtils.checkIfNotNull(value)) {
        var doubleVal = double.parse(value!);
        return doubleVal;
      }
    } on Exception {
      return 0.0;
    }
    return 0.0;
  }

  static bool getJSONBool(Map<String, dynamic> json, String key) {
    if (CommonUtils.checkIfNotNull(key) && json[key] != null) {
      if (json[key] is bool) {
        return json[key] as bool;
      } else if (json[key] is String &&
          CommonUtils.checkIfNotNull(json[key] as String?)) {
        return (((json[key] as String).trim().toLowerCase() == "yes") ||
            ((json[key] as String).trim().toLowerCase() == "true"));
      }
    }
    return false;
  }

  static String getJSONString(Map<String, dynamic> json, String key) {
    if (CommonUtils.checkIfNotNull(key) && json[key] != null) {
      if (json[key] is String) {
        return json[key] as String;
      } else if (json[key] is int) {
        return CommonUtils.getIntToString(json[key] as int);
      } else if (json[key] is String &&
          CommonUtils.checkIfNotNull(json[key] as String?)) {
        return ((((json[key] as String).trim().toLowerCase() == "yes") ||
                ((json[key] as String).trim().toLowerCase() == "true"))
            ? "True"
            : "False");
      }
    }
    return "";
  }

  static int getJSONInt(Map<String, dynamic> json, String key) {
    if (CommonUtils.checkIfNotNull(key) && json[key] != null) {
      if (json[key] is String) {
        return getStringToInt((json[key] as String));
      } else if (json[key] is int) {
        return json[key] as int;
      } else if (json[key] is String &&
          CommonUtils.checkIfNotNull(json[key] as String?)) {
        return ((((json[key] as String).trim().toLowerCase() == "yes") ||
                ((json[key] as String).trim().toLowerCase() == "true"))
            ? 1
            : 0);
      }
    }
    return -1;
  }

  static double getJSONDouble(Map<String, dynamic>? json, String key) {
    if (CommonUtils.checkIfNotNull(key) && json?[key] != null) {
      if (json?[key] is String) {
        return getStringToDouble((json?[key] as String));
      } else if (json?[key] is double) {
        return json?[key] as double;
      } else if (json?[key] is int) {
        return (json?[key] as int).toDouble();
      } else if (json?[key] is String &&
          CommonUtils.checkIfNotNull(json?[key] as String?)) {
        return ((((json?[key] as String).trim().toLowerCase() == "yes") ||
                ((json?[key] as String).trim().toLowerCase() == "true"))
            ? 1
            : 0);
      }
    }
    return 0.0;
  }

  static printLog(String? log) {
    if (checkIfNotNull(log) && kDebugMode) {
      final logMsg = 'DEBUG_LOG: $log';
      int maxLogSize = 1000;
      for (int i = 0; i <= logMsg.length / maxLogSize; i++) {
        int start = i * maxLogSize;
        int end = (i + 1) * maxLogSize;
        end = end > logMsg.length ? logMsg.length : end;

        debugPrintThrottled(logMsg.substring(start, end));
      }
    }
  }

  // New helper methods for converting amount to words (Indian currency)
  static String amountInWords(num amount) {
    final canonical = amount.toString().contains(RegExp('[eE]'))
        ? amount.toStringAsFixed(12).replaceFirst(RegExp(r'0+$'), '')
        : amount.toString();
    final decimalDigits = canonical.contains('.')
        ? canonical.split('.').last.replaceFirst(RegExp(r'0+$'), '')
        : '';
    int intAmount = amount.floor();
    List<String> belowTen = [
      "",
      "One",
      "Two",
      "Three",
      "Four",
      "Five",
      "Six",
      "Seven",
      "Eight",
      "Nine"
    ];
    List<String> tensMap = [
      "",
      "",
      "Twenty",
      "Thirty",
      "Forty",
      "Fifty",
      "Sixty",
      "Seventy",
      "Eighty",
      "Ninety"
    ];
    List<String> belowTwenty = [
      "Ten",
      "Eleven",
      "Twelve",
      "Thirteen",
      "Fourteen",
      "Fifteen",
      "Sixteen",
      "Seventeen",
      "Eighteen",
      "Nineteen"
    ];
    String result = intAmount == 0 ? "Zero" : "";

    if (intAmount >= 10000000) {
      int crores = intAmount ~/ 10000000;
      result += "${_convertBelowThousand(crores)} Crore ";
      intAmount %= 10000000;
    }
    if (intAmount >= 100000) {
      int lakhs = intAmount ~/ 100000;
      result += "${_convertBelowThousand(lakhs)} Lakh ";
      intAmount %= 100000;
    }
    if (intAmount >= 1000) {
      int thousands = intAmount ~/ 1000;
      result += "${_convertBelowThousand(thousands)} Thousand ";
      intAmount %= 1000;
    }
    if (intAmount >= 100) {
      int hundreds = intAmount ~/ 100;
      result += "${_convertBelowThousand(hundreds)} Hundred ";
      intAmount %= 100;
    }
    if (intAmount > 0) {
      if (result.isNotEmpty) result += "and ";
      if (intAmount < 10) {
        result += belowTen[intAmount];
      } else if (intAmount < 20) {
        result += belowTwenty[intAmount - 10];
      } else {
        int tens = intAmount ~/ 10;
        int ones = intAmount % 10;
        result += tensMap[tens] + (ones > 0 ? " ${belowTen[ones]}" : "");
      }
    }
    if (decimalDigits.isNotEmpty) {
      final decimalWords = decimalDigits
          .split('')
          .map((digit) => belowTen[int.parse(digit)])
          .join(' ');
      result += ' Point $decimalWords';
    }
    return result.trim();
  }

  static String _convertBelowThousand(int number) {
    List<String> belowTen = [
      "",
      "One",
      "Two",
      "Three",
      "Four",
      "Five",
      "Six",
      "Seven",
      "Eight",
      "Nine"
    ];
    List<String> tensMap = [
      "",
      "",
      "Twenty",
      "Thirty",
      "Forty",
      "Fifty",
      "Sixty",
      "Seventy",
      "Eighty",
      "Ninety"
    ];
    List<String> belowTwenty = [
      "Ten",
      "Eleven",
      "Twelve",
      "Thirteen",
      "Fourteen",
      "Fifteen",
      "Sixteen",
      "Seventeen",
      "Eighteen",
      "Nineteen"
    ];
    String result = "";
    if (number >= 100) {
      int hundreds = number ~/ 100;
      result += "${belowTen[hundreds]} Hundred ";
      number %= 100;
    }
    if (number > 0) {
      if (number < 10) {
        result += belowTen[number];
      } else if (number < 20) {
        result += belowTwenty[number - 10];
      } else {
        int tens = number ~/ 10;
        int ones = number % 10;
        result += tensMap[tens] + (ones > 0 ? " ${belowTen[ones]}" : "");
      }
    }
    return result.trim();
  }

  // Get a color that properly contrasts with the background
  static Color getContrastingColor(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    return brightness == Brightness.dark ? Colors.white : Colors.black;
  }

  // Check if we're in dark mode
  static bool isDarkMode(BuildContext context) {
    return Theme.of(context).brightness == Brightness.dark;
  }
}

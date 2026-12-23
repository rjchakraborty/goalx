import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:goal_x/utils/common_utils.dart';
import 'package:goal_x/controllers/home_controller.dart';
import 'package:goal_x/storage/key_value_store.dart';
import '../models/currency.dart';

class StorageManager {
  static final StorageManager _instance = StorageManager._internal();
  factory StorageManager() => _instance;
  StorageManager._internal();

  /// Reactive revision bumped whenever onboarding, payday, baseline rhythm,
  /// or insight dismissal preferences change across tabs or routes.
  static final RxInt rhythmRevision = 0.obs;

  final GoalXKeyValueStore _storage = GoalXKeyValueStore();

  static const String _currencyKey = 'selected_currency';
  static const String _backupHistoryKey = 'backup_history';
  static const String _themeModeKey = 'theme_mode';
  static const String _calculatorStateKey = 'calculator_state';
  static const String _aiSuggestionsEnabledKey = 'ai_suggestions_enabled';
  static const String _onboardingCompletedKey = 'onboarding_completed';
  static const String _paydayDayOfMonthKey = 'payday_day_of_month';
  static const String _lastPaydaySplitMonthKey = 'last_payday_split_month';
  static const String _defaultPaydayAmountKey = 'default_payday_amount';
  static const String _monthlyBaselineIncomeKey = 'monthly_baseline_income';
  static const String _monthlyBaselineExpensesKey = 'monthly_baseline_expenses';
  static const String _analyticsOptOutKey = 'analytics_opt_out';
  static const String _dismissedInsightsKey = 'dismissed_insights_v1';
  static const String _defaultInflationKey = 'v120_default_inflation_percent';
  static const String _dashboardForecastKey = 'v120_dashboard_forecast_enabled';
  static const Set<String> _goalPreferenceKeys = {
    _currencyKey, _aiSuggestionsEnabledKey, 'notifications_enabled',
    'notifications_goal_reminders_enabled', 'notifications_milestones_enabled',
  };

  // Add calculator state key to the list of keys to backup
  static const List<String> _allStorageKeys = [
    _currencyKey,
    _themeModeKey,
    _calculatorStateKey,
    _aiSuggestionsEnabledKey,
    // Add other keys here that should be included in backup
    'notifications_enabled',
    'notifications_goal_reminders_enabled',
    'notifications_milestones_enabled',
    'last_sync_date',
    _onboardingCompletedKey,
    _paydayDayOfMonthKey,
    _lastPaydaySplitMonthKey,
    _defaultPaydayAmountKey,
    _monthlyBaselineIncomeKey,
    _monthlyBaselineExpensesKey,
    _analyticsOptOutKey,
    // etc.
  ];

  // Update supportedCurrencies to use Currency model
  static final List<Currency> supportedCurrencies = [
    // Major currencies
    Currency(name: 'USD', symbol: '\$', exchangeRateToUSD: 1.0),
    Currency(name: 'EUR', symbol: '€', exchangeRateToUSD: 1.08),
    Currency(name: 'GBP', symbol: '£', exchangeRateToUSD: 1.27),
    Currency(name: 'JPY', symbol: '¥', exchangeRateToUSD: 0.0074),
    Currency(name: 'INR', symbol: '₹', exchangeRateToUSD: 0.012),

    // Asia-Pacific
    Currency(name: 'CNY', symbol: '¥', exchangeRateToUSD: 0.14), // Chinese Yuan
    Currency(
        name: 'AUD',
        symbol: 'A\$',
        exchangeRateToUSD: 0.65), // Australian Dollar
    Currency(
        name: 'CAD', symbol: 'C\$', exchangeRateToUSD: 0.74), // Canadian Dollar
    Currency(
        name: 'SGD',
        symbol: 'S\$',
        exchangeRateToUSD: 0.74), // Singapore Dollar
    Currency(
        name: 'HKD',
        symbol: 'HK\$',
        exchangeRateToUSD: 0.13), // Hong Kong Dollar
    Currency(
        name: 'NZD',
        symbol: 'NZ\$',
        exchangeRateToUSD: 0.61), // New Zealand Dollar
    Currency(
        name: 'KRW',
        symbol: '₩',
        exchangeRateToUSD: 0.00075), // South Korean Won
    Currency(name: 'THB', symbol: '฿', exchangeRateToUSD: 0.029), // Thai Baht
    Currency(
        name: 'IDR',
        symbol: 'Rp',
        exchangeRateToUSD: 0.000063), // Indonesian Rupiah
    Currency(
        name: 'MYR',
        symbol: 'RM',
        exchangeRateToUSD: 0.22), // Malaysian Ringgit
    Currency(
        name: 'PHP', symbol: '₱', exchangeRateToUSD: 0.018), // Philippine Peso
    Currency(
        name: 'VND',
        symbol: '₫',
        exchangeRateToUSD: 0.000040), // Vietnamese Dong

    // Europe (non-Euro)
    Currency(name: 'CHF', symbol: 'Fr', exchangeRateToUSD: 1.13), // Swiss Franc
    Currency(
        name: 'SEK', symbol: 'kr', exchangeRateToUSD: 0.096), // Swedish Krona
    Currency(
        name: 'NOK', symbol: 'kr', exchangeRateToUSD: 0.094), // Norwegian Krone
    Currency(
        name: 'DKK', symbol: 'kr', exchangeRateToUSD: 0.14), // Danish Krone
    Currency(
        name: 'PLN', symbol: 'zł', exchangeRateToUSD: 0.25), // Polish Zloty
    Currency(
        name: 'CZK', symbol: 'Kč', exchangeRateToUSD: 0.044), // Czech Koruna
    Currency(
        name: 'RUB', symbol: '₽', exchangeRateToUSD: 0.011), // Russian Ruble
    Currency(
        name: 'TRY', symbol: '₺', exchangeRateToUSD: 0.029), // Turkish Lira
    Currency(
        name: 'UAH',
        symbol: '₴',
        exchangeRateToUSD: 0.025), // Ukrainian Hryvnia

    // Americas
    Currency(
        name: 'BRL', symbol: 'R\$', exchangeRateToUSD: 0.20), // Brazilian Real
    Currency(
        name: 'MXN', symbol: 'Mex\$', exchangeRateToUSD: 0.059), // Mexican Peso
    Currency(
        name: 'ARS', symbol: '\$', exchangeRateToUSD: 0.0011), // Argentine Peso
    Currency(
        name: 'CLP', symbol: '\$', exchangeRateToUSD: 0.0011), // Chilean Peso
    Currency(
        name: 'COP',
        symbol: '\$',
        exchangeRateToUSD: 0.00025), // Colombian Peso

    // Middle East & Africa
    Currency(name: 'AED', symbol: 'د.إ', exchangeRateToUSD: 0.27), // UAE Dirham
    Currency(name: 'SAR', symbol: '﷼', exchangeRateToUSD: 0.27), // Saudi Riyal
    Currency(
        name: 'ILS', symbol: '₪', exchangeRateToUSD: 0.28), // Israeli Shekel
    Currency(
        name: 'ZAR',
        symbol: 'R',
        exchangeRateToUSD: 0.055), // South African Rand
  ];

  // Mapping of country/locale codes to currency codes
  // This helps detect the user's likely currency based on their device locale
  static const Map<String, String> _localeToCurrency = {
    // United States
    'en_US': 'USD',
    'es_US': 'USD',

    // European Union countries (Euro zone - countries that actually use EUR)
    'de_DE': 'EUR', // Germany
    'fr_FR': 'EUR', // France
    'es_ES': 'EUR', // Spain
    'it_IT': 'EUR', // Italy
    'nl_NL': 'EUR', // Netherlands
    'pt_PT': 'EUR', // Portugal
    'el_GR': 'EUR', // Greece
    'fi_FI': 'EUR', // Finland
    'ga_IE': 'EUR', // Ireland
    'lb_LU': 'EUR', // Luxembourg
    'fr_BE': 'EUR', // Belgium (French)
    'nl_BE': 'EUR', // Belgium (Dutch)
    'de_AT': 'EUR', // Austria
    'sk_SK': 'EUR', // Slovakia
    'sl_SI': 'EUR', // Slovenia
    'et_EE': 'EUR', // Estonia
    'lv_LV': 'EUR', // Latvia
    'lt_LT': 'EUR', // Lithuania
    'mt_MT': 'EUR', // Malta
    'hr_HR': 'EUR', // Croatia

    // United Kingdom
    'en_GB': 'GBP',
    'cy_GB': 'GBP',
    'gd_GB': 'GBP',

    // Japan
    'ja_JP': 'JPY',

    // India
    'hi_IN': 'INR',
    'en_IN': 'INR',
    'te_IN': 'INR',
    'ta_IN': 'INR',
    'mr_IN': 'INR',
    'bn_IN': 'INR',
    'gu_IN': 'INR',
    'kn_IN': 'INR',
    'ml_IN': 'INR',
    'pa_IN': 'INR',
    'or_IN': 'INR',

    // Americas
    'en_CA': 'CAD', // Canada
    'fr_CA': 'CAD', // Canada (French)
    'pt_BR': 'BRL', // Brazil
    'es_MX': 'MXN', // Mexico
    'es_AR': 'ARS', // Argentina
    'es_CL': 'CLP', // Chile
    'es_CO': 'COP', // Colombia

    // Asia-Pacific
    'en_AU': 'AUD', // Australia
    'en_NZ': 'NZD', // New Zealand
    'en_SG': 'SGD', // Singapore
    'zh_SG': 'SGD', // Singapore (Chinese)
    'ms_SG': 'SGD', // Singapore (Malay)
    'ta_SG': 'SGD', // Singapore (Tamil)
    'en_HK': 'HKD', // Hong Kong
    'zh_HK': 'HKD', // Hong Kong (Chinese)
    'zh_CN': 'CNY', // China
    'ko_KR': 'KRW', // South Korea
    'th_TH': 'THB', // Thailand
    'id_ID': 'IDR', // Indonesia
    'vi_VN': 'VND', // Vietnam
    'ms_MY': 'MYR', // Malaysia
    'tl_PH': 'PHP', // Philippines
    'en_PH': 'PHP', // Philippines (English)

    // Europe (non-Euro)
    'de_CH': 'CHF', // Switzerland (German)
    'fr_CH': 'CHF', // Switzerland (French)
    'it_CH': 'CHF', // Switzerland (Italian)
    'rm_CH': 'CHF', // Switzerland (Romansh)
    'no_NO': 'NOK', // Norway
    'nb_NO': 'NOK', // Norway (Bokmål)
    'nn_NO': 'NOK', // Norway (Nynorsk)
    'sv_SE': 'SEK', // Sweden
    'da_DK': 'DKK', // Denmark
    'pl_PL': 'PLN', // Poland
    'cs_CZ': 'CZK', // Czech Republic
    'ru_RU': 'RUB', // Russia
    'uk_UA': 'UAH', // Ukraine
    'tr_TR': 'TRY', // Turkey

    // Middle East & Africa
    'ar_SA': 'SAR', // Saudi Arabia
    'ar_AE': 'AED', // UAE
    'he_IL': 'ILS', // Israel
    'af_ZA': 'ZAR', // South Africa
    'en_ZA': 'ZAR', // South Africa (English)
    'zu_ZA': 'ZAR', // South Africa (Zulu)
    'xh_ZA': 'ZAR', // South Africa (Xhosa)
  };

  /// Detects the best currency based on the device's locale.
  /// Returns null if no good match is found.
  Currency? _detectCurrencyFromLocale() {
    try {
      // Get the device's locale
      final locale = ui.PlatformDispatcher.instance.locale;
      final localeString = '${locale.languageCode}_${locale.countryCode}';

      // Try exact match first (e.g., "en_US")
      String? currencyCode = _localeToCurrency[localeString];

      // If no exact match, try country code only
      if (currencyCode == null && locale.countryCode != null) {
        // Try to find any locale that ends with this country code
        final countryCode = locale.countryCode!;
        for (final entry in _localeToCurrency.entries) {
          if (entry.key.endsWith('_$countryCode')) {
            currencyCode = entry.value;
            break;
          }
        }
      }

      // Find the currency from supported currencies
      if (currencyCode != null) {
        for (final currency in supportedCurrencies) {
          if (currency.name == currencyCode) {
            return currency;
          }
        }
      }
    } catch (e) {
      // If locale detection fails, return null to fall back to default
      debugPrint('Error detecting currency from locale: $e');
    }
    return null;
  }

  // Returns the stored Currency, or auto-detects from locale on first launch
  Currency getCurrency() {
    final stored = _storage.read(_currencyKey);
    if (stored != null) {
      try {
        final Map<String, dynamic> jsonMap = json.decode(stored);
        return Currency.fromJson(jsonMap);
      } catch (e) {
        // ignore error and fall back to detection/default
      }
    }

    // First time launch - try to detect currency from device locale
    final detectedCurrency = _detectCurrencyFromLocale();
    if (detectedCurrency != null) {
      // Save the detected currency so we don't detect again
      // (user can always change it manually in settings)
      // Don't show notification for auto-detection
      setCurrency(detectedCurrency, showNotification: false);
      return detectedCurrency;
    }

    // Fallback to USD if detection fails
    return supportedCurrencies[0];
  }

  // Updates storage with currency identified by its name
  void setCurrency(Currency currency, {bool showNotification = true}) {
    _writeSessionPreference(_currencyKey, json.encode(currency.toJson()));

    // Update the controller if it exists
    try {
      HomeController.to.selectedCurrency.value = currency;
    } catch (e) {
      // Controller might not be initialized yet
    }

    if (showNotification) {
      CommonUtils.showCommonToast(
          'Currency Updated', 'You have selected ${currency.name}');
    }
  }

  /// Persist a restored currency before updating the visible selection.
  Future<void> restoreCurrency(Currency currency) async {
    await _storage.write(_currencyKey, json.encode(currency.toJson()));
    try {
      HomeController.to.selectedCurrency.value = currency;
    } catch (e) {
      // The home controller may not exist during an early restore.
    }
  }

  /// Shared persistence boundary for reviewed chat and Settings operations.
  /// Currency changes display units only; no financial amount is rewritten.
  Future<void> persistGoalPreferences({
    Currency? currency,
    bool? smartSuggestions,
    bool? notificationsEnabled,
    bool? goalRemindersEnabled,
    bool? milestonesEnabled,
  }) async {
    Currency? canonicalCurrency;
    if (currency != null) {
      final matches = supportedCurrencies.where((item) => item.name == currency.name);
      if (matches.length != 1) {
        throw ArgumentError('Choose a supported display currency.');
      }
      canonicalCurrency = matches.single;
    }
    final values = <String, dynamic>{
      if (canonicalCurrency != null) _currencyKey: json.encode(canonicalCurrency.toJson()),
      if (smartSuggestions != null) _aiSuggestionsEnabledKey: smartSuggestions,
      if (notificationsEnabled != null) 'notifications_enabled': notificationsEnabled,
      if (goalRemindersEnabled != null) 'notifications_goal_reminders_enabled': goalRemindersEnabled,
      if (milestonesEnabled != null) 'notifications_milestones_enabled': milestonesEnabled,
    };
    if (values.isEmpty) throw ArgumentError('Choose a preference to change.');
    await _storage.writeDurableBatch(values);
    if (canonicalCurrency != null) {
      try {
        HomeController.to.selectedCurrency.value = canonicalCurrency;
      } catch (_) {
        // Home may not exist during early initialization or restore.
      }
    }
  }

  Map<String, dynamic> goalPreferenceValues() => {
    for (final key in _goalPreferenceKeys)
      if (_storage.containsKey(key)) key: _storage.read(key),
  };

  /// Restore exactly the keys captured before a failed shared operation.
  Future<void> restoreGoalPreferenceValues(Map<String, dynamic> values) async {
    if (values.keys.any((key) => !_goalPreferenceKeys.contains(key))) {
      throw ArgumentError('Only goal-relevant preferences can be restored.');
    }
    await _storage.writeDurableBatch(values,
        removeKeys: _goalPreferenceKeys.difference(values.keys.toSet()));
    final encoded = values[_currencyKey];
    if (encoded is String) {
      final currency = Currency.fromJson(jsonDecode(encoded));
      try {
        HomeController.to.selectedCurrency.value = currency;
      } catch (_) {
        // Home may not exist during initialization or restore.
      }
    }
  }

  // Get theme mode from storage
  ThemeMode getThemeMode() {
    final storedValue = _storage.read(_themeModeKey);
    if (storedValue != null) {
      switch (storedValue) {
        case 'light':
          return ThemeMode.light;
        case 'dark':
          return ThemeMode.dark;
        case 'system':
          return ThemeMode.system;
      }
    }
    return ThemeMode.system; // Default to system theme
  }

  // Save theme mode to storage
  void setThemeMode(ThemeMode mode) {
    String themeValue;
    switch (mode) {
      case ThemeMode.light:
        themeValue = 'light';
        break;
      case ThemeMode.dark:
        themeValue = 'dark';
        break;
      case ThemeMode.system:
        themeValue = 'system';
        break;
    }
    _writeSessionPreference(_themeModeKey, themeValue);
  }

  // AI Suggestions settings
  /// Check if AI-powered answer suggestions are enabled.
  /// Disabled by default so quick replies stay local and do not spend credits.
  bool isAiSuggestionsEnabled() {
    return _storage.read(_aiSuggestionsEnabledKey) ?? false;
  }

  /// Enable or disable AI-powered answer suggestions.
  /// When disabled, falls back to static local suggestions (no credits used).
  void setAiSuggestionsEnabled(bool enabled) {
    _writeSessionPreference(_aiSuggestionsEnabledKey, enabled);
  }

  // ── v1.1.0 Ritual, Rhythm & Privacy Preferences ─────────────────────────────

  bool isOnboardingCompleted() {
    return _storage.read(_onboardingCompletedKey) == true;
  }

  Future<void> setOnboardingCompleted(bool value) async {
    await _storage.write(_onboardingCompletedKey, value);
    rhythmRevision.value++;
  }

  int getPaydayDayOfMonth() {
    final raw = _storage.read(_paydayDayOfMonthKey);
    if (raw is int) return raw.clamp(1, 28);
    if (raw is num) return raw.toInt().clamp(1, 28);
    return 1;
  }

  Future<void> setPaydayDayOfMonth(int day) async {
    await _storage.write(_paydayDayOfMonthKey, day.clamp(1, 28));
    rhythmRevision.value++;
  }

  String? getLastPaydaySplitMonth() {
    final raw = _storage.read(_lastPaydaySplitMonthKey);
    if (raw is String && raw.trim().isNotEmpty) return raw.trim();
    return null;
  }

  Future<void> setLastPaydaySplitMonth(String yyyyMm) async {
    await _storage.write(_lastPaydaySplitMonthKey, yyyyMm.trim());
    rhythmRevision.value++;
  }

  double? getDefaultPaydayAmount() {
    final raw = _storage.read(_defaultPaydayAmountKey);
    if (raw is num && raw.isFinite && raw > 0) return raw.toDouble();
    return null;
  }

  Future<void> setDefaultPaydayAmount(double? amount) async {
    if (amount == null || !amount.isFinite || amount <= 0) {
      await _storage.remove(_defaultPaydayAmountKey);
      rhythmRevision.value++;
      return;
    }
    await _storage.write(_defaultPaydayAmountKey, amount);
    rhythmRevision.value++;
  }

  double? getMonthlyBaselineIncome() {
    final raw = _storage.read(_monthlyBaselineIncomeKey);
    if (raw is num && raw.isFinite && raw > 0) return raw.toDouble();
    return null;
  }

  Future<void> setMonthlyBaselineIncome(double? amount) async {
    if (amount == null || !amount.isFinite || amount <= 0) {
      await _storage.remove(_monthlyBaselineIncomeKey);
      rhythmRevision.value++;
      return;
    }
    await _storage.write(_monthlyBaselineIncomeKey, amount);
    rhythmRevision.value++;
  }

  double? getMonthlyBaselineExpenses() {
    final raw = _storage.read(_monthlyBaselineExpensesKey);
    if (raw is num && raw.isFinite && raw > 0) return raw.toDouble();
    return null;
  }

  Future<void> setMonthlyBaselineExpenses(double? amount) async {
    if (amount == null || !amount.isFinite || amount <= 0) {
      await _storage.remove(_monthlyBaselineExpensesKey);
      rhythmRevision.value++;
      return;
    }
    await _storage.write(_monthlyBaselineExpensesKey, amount);
    rhythmRevision.value++;
  }

  bool isAnalyticsOptOut() {
    return _storage.read(_analyticsOptOutKey) == true;
  }

  Future<void> setAnalyticsOptOut(bool optOut) async {
    await _storage.write(_analyticsOptOutKey, optOut);
  }

  bool isInsightDismissedForDate(String insightId, String yyyyMmDd) {
    final raw = _storage.read(_dismissedInsightsKey);
    if (raw is! Map) return false;
    return raw[insightId]?.toString() == yyyyMmDd;
  }

  Future<void> dismissInsightForDate(String insightId, String yyyyMmDd) async {
    final raw = _storage.read(_dismissedInsightsKey);
    final updated = raw is Map
        ? Map<String, dynamic>.from(raw)
        : <String, dynamic>{};
    updated[insightId] = yyyyMmDd;
    await _storage.write(_dismissedInsightsKey, updated);
    rhythmRevision.value++;
  }

  double getDefaultInflationPercent() {
    final raw = _storage.read(_defaultInflationKey);
    if (raw is num && raw.isFinite) {
      return raw.toDouble().clamp(0.0, 20.0);
    }
    return 6.0;
  }

  Future<void> setDefaultInflationPercent(double value) async {
    final clamped = value.isFinite ? value.clamp(0.0, 20.0) : 6.0;
    await _storage.write(_defaultInflationKey, clamped);
    rhythmRevision.value++;
  }

  bool isDashboardForecastEnabled() {
    return _storage.read(_dashboardForecastKey) == true;
  }

  Future<void> setDashboardForecastEnabled(bool value) async {
    await _storage.write(_dashboardForecastKey, value);
    rhythmRevision.value++;
  }

  double? getGoalForecastReturnOverride(String goalUuid) {
    final raw = _storage.read('v120_goal_forecast_return_$goalUuid');
    if (raw is num && raw.isFinite) {
      return raw.toDouble().clamp(0.0, 30.0);
    }
    return null;
  }

  Future<void> setGoalForecastReturnOverride(
    String goalUuid,
    double? value,
  ) async {
    final key = 'v120_goal_forecast_return_$goalUuid';
    if (value == null || !value.isFinite) {
      await _storage.remove(key);
    } else {
      await _storage.write(key, value.clamp(0.0, 30.0));
    }
    rhythmRevision.value++;
  }

  double? getGoalForecastInflationOverride(String goalUuid) {
    final raw = _storage.read('v120_goal_forecast_inflation_$goalUuid');
    if (raw is num && raw.isFinite) {
      return raw.toDouble().clamp(0.0, 20.0);
    }
    return null;
  }

  Future<void> setGoalForecastInflationOverride(
    String goalUuid,
    double? value,
  ) async {
    final key = 'v120_goal_forecast_inflation_$goalUuid';
    if (value == null || !value.isFinite) {
      await _storage.remove(key);
    } else {
      await _storage.write(key, value.clamp(0.0, 20.0));
    }
    rhythmRevision.value++;
  }

  Future<void> clearGoalForecastOverrides(String goalUuid) async {
    await _storage.remove('v120_goal_forecast_return_$goalUuid');
    await _storage.remove('v120_goal_forecast_inflation_$goalUuid');
    rhythmRevision.value++;
  }

  // These controls apply immediately in memory; report a failed disk write
  // without swallowing errors from awaited restore or deletion operations.
  void _writeSessionPreference(String key, dynamic value) {
    unawaited(_storage.write(key, value).catchError((Object error) {
      CommonUtils.printLog(
          'Preference persistence failed: ${error.runtimeType}');
      CommonUtils.showCommonToast('Setting not saved',
          'This change applies for this session. Please try again.');
    }));
  }

  // Backup history methods
  List<Map<String, dynamic>> getBackupHistory() {
    final dynamic history = _storage.read(_backupHistoryKey);
    if (history == null || history is! List) {
      return [];
    }

    return List<Map<String, dynamic>>.from(history.map((item) {
      if (item is Map) {
        return Map<String, dynamic>.from(item);
      }
      return <String, dynamic>{};
    }).where((item) => item.isNotEmpty));
  }

  Future<void> saveBackupHistory(List<Map<String, dynamic>> history) async {
    await _storage.write(_backupHistoryKey, history);
  }

  // Get all storage data as a map for backup
  Map<String, dynamic> getAllStorageData() {
    final Map<String, dynamic> data = {};

    // Get standard preferences data
    for (var key in _allStorageKeys) {
      if (key == _currencyKey) continue; // Currency is handled separately
      if (key == _calculatorStateKey)
        continue; // Calculator state is handled separately

      final value = _storage.read(key);
      if (value != null) {
        data[key] = value;
      }
    }

    return data;
  }

  // Restore preferences from backup
  Future<void> restorePreferences(Map<String, dynamic> preferences) async {
    // Create a copy to avoid modifying the original
    final prefsCopy = Map<String, dynamic>.from(preferences);

    // Extract calculator state if present
    Map<String, dynamic> calculatorState = {};
    if (prefsCopy.containsKey(_calculatorStateKey)) {
      calculatorState[_calculatorStateKey] =
          prefsCopy.remove(_calculatorStateKey);
    }

    // Restore regular preferences
    for (final entry in prefsCopy.entries) {
      final key = entry.key;
      if (key != _currencyKey) {
        // Currency is handled separately
        await _storage.write(key, entry.value);
      }
    }

    // Apply theme mode after restore
    if (preferences.containsKey(_themeModeKey)) {
      final themeMode = getThemeMode();
      Get.changeThemeMode(themeMode);
    }
  }

  // Generic write method for user profile and other data
  Future<void> writeData(String key, dynamic value) async {
    await _storage.write(key, value);
  }

  // Generic read method for user profile and other data
  T? readData<T>(String key) {
    return _storage.read(key);
  }

  // Generic remove method for user profile and other data
  Future<void> removeData(String key) async {
    await _storage.remove(key);
  }
}

import 'package:flutter/material.dart';

/// Extension on ThemeData to provide colors for different account types
class AccountColors extends ThemeExtension<AccountColors> {
  final Color mutualFund;
  final Color stock;
  final Color bankSavings;
  final Color fixedDeposit;
  final Color piggyBank;
  final Color defaultAccount;

  AccountColors({
    required this.mutualFund,
    required this.stock,
    required this.bankSavings,
    required this.fixedDeposit,
    required this.piggyBank,
    required this.defaultAccount,
  });

  @override
  ThemeExtension<AccountColors> copyWith({
    Color? mutualFund,
    Color? stock,
    Color? bankSavings,
    Color? fixedDeposit,
    Color? piggyBank,
    Color? defaultAccount,
  }) {
    return AccountColors(
      mutualFund: mutualFund ?? this.mutualFund,
      stock: stock ?? this.stock,
      bankSavings: bankSavings ?? this.bankSavings,
      fixedDeposit: fixedDeposit ?? this.fixedDeposit,
      piggyBank: piggyBank ?? this.piggyBank,
      defaultAccount: defaultAccount ?? this.defaultAccount,
    );
  }

  @override
  ThemeExtension<AccountColors> lerp(
      ThemeExtension<AccountColors>? other, double t) {
    if (other is! AccountColors) {
      return this;
    }

    return AccountColors(
      mutualFund: Color.lerp(mutualFund, other.mutualFund, t)!,
      stock: Color.lerp(stock, other.stock, t)!,
      bankSavings: Color.lerp(bankSavings, other.bankSavings, t)!,
      fixedDeposit: Color.lerp(fixedDeposit, other.fixedDeposit, t)!,
      piggyBank: Color.lerp(piggyBank, other.piggyBank, t)!,
      defaultAccount: Color.lerp(defaultAccount, other.defaultAccount, t)!,
    );
  }

  // Get color for specific account type
  Color getColorForType(String type) {
    switch (type) {
      case 'mutualFund':
        return mutualFund;
      case 'stock':
        return stock;
      case 'bankSavings':
        return bankSavings;
      case 'fixedDeposit':
        return fixedDeposit;
      case 'piggyBank':
        return piggyBank;
      default:
        return defaultAccount;
    }
  }

  static AccountColors light = AccountColors(
    mutualFund: const Color(0xFF2E7D32),
    stock: const Color(0xFF1565C0),
    bankSavings: const Color(0xFF6A1B9A),
    fixedDeposit: const Color(0xFFE65100),
    piggyBank: const Color(0xFFAD1457),
    defaultAccount: const Color(0xFF455A64),
  );

  static AccountColors dark = AccountColors(
    mutualFund: const Color(0xFF81C784), // Light Green
    stock: const Color(0xFF64B5F6), // Light Blue
    bankSavings: const Color(0xFFBA68C8), // Light Purple
    fixedDeposit: const Color(0xFFFFB74D), // Light Orange
    piggyBank: const Color(0xFFF06292), // Light Pink
    defaultAccount: const Color(0xFF90A4AE), // Light Blue Grey
  );
}

import 'package:flutter/material.dart';

/// Types of searchable entities in the app.
enum SearchResultType { goal, transaction, account }

/// A single search result from the local search system.
///
/// Wraps the original data object (SavingsGoal, AccountTransaction, or Account)
/// with display-friendly fields for rendering in search results UI.
class SearchResult {
  final SearchResultType type;
  final String title;
  final String subtitle;
  final IconData icon;

  /// The original model object for navigation (SavingsGoal / AccountTransaction / Account).
  final dynamic data;

  const SearchResult({
    required this.type,
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.data,
  });

  /// Section header label for grouping results by type.
  String get sectionLabel {
    switch (type) {
      case SearchResultType.goal:
        return 'Goals';
      case SearchResultType.transaction:
        return 'Transactions';
      case SearchResultType.account:
        return 'Accounts';
    }
  }
}

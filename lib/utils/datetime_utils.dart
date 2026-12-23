import 'package:intl/intl.dart';

/// Centralized date/time formatting utility for consistent, user-friendly displays
/// Keep all date/time formatting here to avoid redundancy and maintain consistency
class DateTimeUtils {
  // ==================== TRANSACTION & HISTORY DATES ====================

  /// Formats a past DateTime in a friendly, relative way (for transactions, history)
  /// Examples: "Today at 3:45 PM", "Yesterday at 10:30 AM", "Monday, 3:45 PM", "Jan 12, 2024, 3:45 PM"
  static String formatFriendlyDateTime(DateTime dateTime) {
    final now = DateTime.now();
    final localDate = dateTime.toLocal();
    final difference = daysBetween(localDate, now);

    if (difference == 0) {
      return "Today at ${DateFormat('h:mm a').format(localDate)}";
    } else if (difference == 1) {
      return "Yesterday at ${DateFormat('h:mm a').format(localDate)}";
    } else if (difference > 1 && difference < 7) {
      return DateFormat('EEEE, h:mm a')
          .format(localDate); // e.g. Monday, 3:45 PM
    } else {
      return DateFormat('MMM d, yyyy, h:mm a')
          .format(localDate); // e.g. Jan 12, 2024, 3:45 PM
    }
  }

  /// Simple transaction date format (no time needed)
  /// Example: "Jan 15, 2024"
  static String formatTransactionDate(DateTime dateTime) {
    return DateFormat('MMM dd, yyyy').format(dateTime);
  }

  // ==================== TARGET & FUTURE DATES ====================

  /// Formats future target dates (for goals, deadlines)
  /// Example: "Dec 25, 2024"
  static String formatTargetDate(DateTime dateTime) {
    return DateFormat('MMM dd, yyyy').format(dateTime);
  }

  /// Formats target date with relative info
  /// Examples: "Today", "Tomorrow", "In 5 days", "Dec 25, 2024"
  static String formatTargetDateWithContext(DateTime targetDate) {
    final now = DateTime.now();
    final difference = daysBetween(now, targetDate);

    if (difference == 0) {
      return "Today";
    } else if (difference == 1) {
      return "Tomorrow";
    } else if (difference > 0 && difference <= 7) {
      return "In $difference days";
    } else if (difference < 0) {
      return "Overdue by ${-difference} days";
    } else {
      return formatTargetDate(targetDate);
    }
  }

  // ==================== BACKUP & SYSTEM DATES ====================

  /// Formats backup/system dates with time in a compact, readable way
  /// Example: "Feb 12, 2026 • 3:45 PM"
  static String formatBackupDateTime(DateTime dateTime) {
    final datePart = DateFormat('MMM dd, yyyy').format(dateTime);
    final timePart = DateFormat('h:mm a').format(dateTime);
    return '$datePart • $timePart';
  }

  // ==================== CHART & ANALYTICS DATES ====================

  /// Format for month selection and display in charts
  /// Example: "Jan 2024"
  static String formatMonth(DateTime dateTime) {
    return DateFormat('MMM yyyy').format(dateTime);
  }

  /// Short date format for charts and compact displays
  /// Example: "15 Jan" or "1/15"
  static String formatShortDate(DateTime dateTime) {
    return DateFormat('d/M').format(dateTime);
  }

  /// Compact month-year format for analytics
  /// Example: "Jan '24"
  static String formatCompactMonthYear(DateTime dateTime) {
    return DateFormat('MMM \'yy').format(dateTime);
  }

  // ==================== FORM & INPUT DATES ====================

  /// Standard date format for forms and date pickers (ISO-like but readable)
  /// Example: "2024-01-15"
  static String formatDateForInput(DateTime dateTime) {
    return DateFormat('yyyy-MM-dd').format(dateTime);
  }

  /// Maturity date format
  /// Example: "Dec 25, 2024"
  static String formatMaturityDate(DateTime dateTime) {
    return formatTargetDate(dateTime);
  }

  // ==================== UTILITY METHODS ====================

  /// Get date difference in days between two dates
  static int daysBetween(DateTime from, DateTime to) {
    from = DateTime(from.year, from.month, from.day);
    to = DateTime(to.year, to.month, to.day);
    return (to.difference(from).inHours / 24).round();
  }

  /// Get remaining days message
  /// Examples: "Due today", "1 day left", "5 days left", "15 days remaining"
  static String getRemainingDaysMessage(DateTime targetDate) {
    final now = DateTime.now();
    final difference = daysBetween(now, targetDate);

    if (difference < 0) {
      return 'Overdue by ${-difference} days';
    } else if (difference == 0) {
      return 'Due today';
    } else if (difference == 1) {
      return '1 day left';
    } else if (difference <= 7) {
      return '$difference days left';
    } else {
      return '$difference days remaining';
    }
  }

  /// Check if two dates are the same year and month
  static bool isSameMonth(DateTime date1, DateTime date2) {
    return date1.year == date2.year && date1.month == date2.month;
  }

  /// Get normalized date (removes time component)
  static DateTime normalizeDate(DateTime date) {
    return DateTime(date.year, date.month, date.day);
  }
}

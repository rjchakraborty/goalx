import 'dart:math';

class Quote {
  final String text;
  final String author;
  final String? category;

  Quote({
    required this.text,
    required this.author,
    this.category,
  });
}

class QuoteManager {
  static final QuoteManager _instance = QuoteManager._internal();

  factory QuoteManager() => _instance;

  QuoteManager._internal();

  static QuoteManager get instance => _instance;

  final Random _random = Random();

  // Original GoalX copy; no third-party quotation permissions required.
  final List<Quote> _quotes = [
    Quote(
      text: "Give each saving a purpose you can name.",
      author: "GoalX",
      category: "finance",
    ),
    Quote(
      text: "A clear record helps you see your next step.",
      author: "GoalX",
      category: "finance",
    ),
    Quote(
      text: "Plan with the money you have recorded today.",
      author: "GoalX",
      category: "finance",
    ),
    Quote(
      text: "Small contributions can keep a goal in view.",
      author: "GoalX",
      category: "finance",
    ),
    Quote(
      text: "Leave room in your plan for everyday needs.",
      author: "GoalX",
      category: "finance",
    ),
    Quote(
      text: "Choose a goal that matters to your life.",
      author: "GoalX",
      category: "goals",
    ),
    Quote(
      text: "Turn a distant wish into a clear next step.",
      author: "GoalX",
      category: "goals",
    ),
    Quote(
      text: "Your target can change as your life changes.",
      author: "GoalX",
      category: "goals",
    ),
    Quote(
      text: "Make your plan clear enough to return to.",
      author: "GoalX",
      category: "goals",
    ),
    Quote(
      text: "A realistic date gives your goal room to grow.",
      author: "GoalX",
      category: "goals",
    ),
    Quote(
      text: "A small step still belongs to the journey.",
      author: "GoalX",
      category: "motivation",
    ),
    Quote(
      text: "Return to your plan at your own pace.",
      author: "GoalX",
      category: "motivation",
    ),
    Quote(
      text: "Progress starts with the next choice you make.",
      author: "GoalX",
      category: "motivation",
    ),
    Quote(
      text: "One difficult month does not define your goal.",
      author: "GoalX",
      category: "motivation",
    ),
    Quote(
      text: "Keep your attention on what you can do next.",
      author: "GoalX",
      category: "motivation",
    ),
    Quote(
      text: "Review your plan as your priorities change.",
      author: "GoalX",
      category: "growth",
    ),
    Quote(
      text: "A useful habit leaves space for real life.",
      author: "GoalX",
      category: "growth",
    ),
    Quote(
      text: "Notice what works, then build on it.",
      author: "GoalX",
      category: "growth",
    ),
    Quote(
      text: "Adjusting your plan is part of moving forward.",
      author: "GoalX",
      category: "growth",
    ),
    Quote(
      text: "Give yourself time to learn from your records.",
      author: "GoalX",
      category: "growth",
    ),
  ];

  /// Get a random quote from all available quotes
  Quote getRandomQuote() {
    return _quotes[_random.nextInt(_quotes.length)];
  }

  /// Get a random quote from a specific category
  Quote? getRandomQuoteByCategory(String category) {
    final categoryQuotes =
        _quotes.where((q) => q.category == category).toList();
    if (categoryQuotes.isEmpty) return null;
    return categoryQuotes[_random.nextInt(categoryQuotes.length)];
  }

  /// Get a quote related to finance or saving
  Quote getFinanceQuote() {
    return getRandomQuoteByCategory('finance') ?? getRandomQuote();
  }

  /// Get a quote related to goals
  Quote getGoalQuote() {
    return getRandomQuoteByCategory('goals') ?? getRandomQuote();
  }

  /// Get a motivational quote
  Quote getMotivationalQuote() {
    return getRandomQuoteByCategory('motivation') ?? getRandomQuote();
  }
}

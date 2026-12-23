# AI ChatBot Module Design Document

## GoalX Dynamic Financial Advisory Bot

> **Version**: 1.0  
> **Date**: January 2025  
> **Architecture**: Multi-stage AI-powered financial planning assistant

---

## 1. Module Overview

### 1.1 Purpose

The AI ChatBot module provides intelligent, conversational financial planning assistance using Google's GenAI through Firebase. It guides users through structured financial questionnaires to generate personalized FIRE (Financial Independence, Retire Early) and retirement planning recommendations.

### 1.2 Core Components

```
lib/modules/ai_chatbot/
├── controllers/
│   ├── ai_chatbot_controller.dart
│   ├── conversation_state_controller.dart
│   └── form_generator_controller.dart
├── models/
│   ├── conversation_state.dart
│   ├── financial_question.dart
│   ├── form_schema.dart
│   └── financial_plan.dart
├── services/
│   ├── gemini_suggestion_service.dart
│   ├── form_generation_service.dart
│   └── plan_computation_service.dart
├── widgets/
│   ├── chat_interface.dart
│   ├── dynamic_form_widget.dart
│   ├── suggestion_chips.dart
│   └── plan_results_widget.dart
└── screens/
    └── ai_chatbot_screen.dart
```

---

## 2. Finite State Machine (FSM)

### 2.1 State Definitions

| State             | Input                    | Action                      | Next State               |
| ----------------- | ------------------------ | --------------------------- | ------------------------ |
| `LISTENING`       | User free-form text      | Detect intent via Gemini    | `SUGGESTING`             |
| `SUGGESTING`      | AI-generated suggestions | Show question buttons       | `AWAIT_SELECTION`        |
| `AWAIT_SELECTION` | User taps suggestion     | Load JSON form schema       | `FORM_FILLING`           |
| `FORM_FILLING`    | User submits form        | Validate & store data       | `PROCESSING_PLAN`        |
| `PROCESSING_PLAN` | —                        | Compute financial plan      | `RENDER_RESULTS`         |
| `RENDER_RESULTS`  | —                        | Display plan & next actions | `LISTENING` / `END_FLOW` |

### 2.2 State Transitions

```dart
enum ConversationState {
  listening,
  suggesting,
  awaitSelection,
  formFilling,
  processingPlan,
  renderResults,
  endFlow
}
```

---

## 3. Data Models

### 3.1 Conversation State Model

```dart
@Entity()
class ConversationContext {
  @Id()
  int id = 0;

  String uuid;
  String userId;
  ConversationState currentState;
  String? currentQuestionId;
  String collectedData; // JSON string of user responses

  @Property(type: PropertyType.dateNano)
  DateTime createdAt;

  @Property(type: PropertyType.dateNano)
  DateTime updatedAt;

  ConversationContext({
    required this.userId,
    this.currentState = ConversationState.listening,
    String? uuid,
    this.collectedData = '{}',
    DateTime? createdAt,
    DateTime? updatedAt,
  }) : uuid = uuid ?? const Uuid().v4(),
       createdAt = createdAt ?? DateTime.now(),
       updatedAt = updatedAt ?? DateTime.now();

  void touch() {
    updatedAt = DateTime.now();
  }
}
```

### 3.2 Financial Question Model

```dart
class FinancialQuestion {
  final String id;
  final String title;
  final String description;
  final QuestionCategory category;
  final List<String> keywords;
  final FormSchema formSchema;

  FinancialQuestion({
    required this.id,
    required this.title,
    required this.description,
    required this.category,
    required this.keywords,
    required this.formSchema,
  });
}

enum QuestionCategory {
  retirementPlanning,
  emergencyFund,
  debtManagement,
  investmentStrategy,
  fireCalculation,
  savingsGoals
}
```

### 3.3 Form Schema Model

```dart
class FormSchema {
  final String id;
  final String title;
  final List<FormField> fields;
  final Map<String, dynamic> validationRules;

  FormSchema({
    required this.id,
    required this.title,
    required this.fields,
    this.validationRules = const {},
  });

  factory FormSchema.fromJson(Map<String, dynamic> json) => FormSchema(
    id: json['id'],
    title: json['title'],
    fields: (json['fields'] as List)
        .map((f) => FormField.fromJson(f))
        .toList(),
    validationRules: json['validationRules'] ?? {},
  );
}

class FormField {
  final String id;
  final String label;
  final FieldType type;
  final bool required;
  final String? placeholder;
  final dynamic defaultValue;
  final Map<String, dynamic> validation;

  FormField({
    required this.id,
    required this.label,
    required this.type,
    this.required = false,
    this.placeholder,
    this.defaultValue,
    this.validation = const {},
  });

  factory FormField.fromJson(Map<String, dynamic> json) => FormField(
    id: json['id'],
    label: json['label'],
    type: FieldType.values.byName(json['type']),
    required: json['required'] ?? false,
    placeholder: json['placeholder'],
    defaultValue: json['defaultValue'],
    validation: json['validation'] ?? {},
  );
}

enum FieldType { text, number, date, dropdown, slider, currency }
```

---

## 4. JSON Schemas

### 4.1 Retirement Planning Form Schema

```json
{
  "id": "retirement_basic",
  "title": "Retirement Planning Assessment",
  "fields": [
    {
      "id": "current_age",
      "label": "Current Age",
      "type": "number",
      "required": true,
      "placeholder": "Enter your current age",
      "validation": {
        "min": 18,
        "max": 80,
        "errorMessage": "Age must be between 18 and 80"
      }
    },
    {
      "id": "retirement_age",
      "label": "Target Retirement Age",
      "type": "number",
      "required": true,
      "placeholder": "When do you want to retire?",
      "validation": {
        "min": 40,
        "max": 75,
        "errorMessage": "Retirement age must be between 40 and 75"
      }
    },
    {
      "id": "current_savings",
      "label": "Current Total Savings",
      "type": "currency",
      "required": true,
      "placeholder": "Enter your total current savings",
      "validation": {
        "min": 0,
        "errorMessage": "Savings cannot be negative"
      }
    },
    {
      "id": "monthly_contribution",
      "label": "Monthly Savings Contribution",
      "type": "currency",
      "required": true,
      "placeholder": "How much do you save monthly?",
      "validation": {
        "min": 0,
        "errorMessage": "Monthly contribution cannot be negative"
      }
    },
    {
      "id": "risk_tolerance",
      "label": "Investment Risk Tolerance",
      "type": "dropdown",
      "required": true,
      "options": [
        { "value": "conservative", "label": "Conservative (3-5% returns)" },
        { "value": "moderate", "label": "Moderate (6-8% returns)" },
        { "value": "aggressive", "label": "Aggressive (9-12% returns)" }
      ]
    }
  ],
  "validationRules": {
    "retirement_age_greater_than_current": {
      "rule": "retirement_age > current_age",
      "errorMessage": "Retirement age must be greater than current age"
    }
  }
}
```

### 4.2 Emergency Fund Assessment Schema

```json
{
  "id": "emergency_fund",
  "title": "Emergency Fund Planning",
  "fields": [
    {
      "id": "monthly_expenses",
      "label": "Monthly Living Expenses",
      "type": "currency",
      "required": true,
      "placeholder": "Enter your monthly expenses",
      "validation": {
        "min": 1000,
        "errorMessage": "Monthly expenses must be at least ₹1,000"
      }
    },
    {
      "id": "job_stability",
      "label": "Job Security Level",
      "type": "dropdown",
      "required": true,
      "options": [
        { "value": "high", "label": "High (Government/Stable company)" },
        { "value": "medium", "label": "Medium (Regular employment)" },
        { "value": "low", "label": "Low (Freelance/Variable income)" }
      ]
    },
    {
      "id": "dependents",
      "label": "Number of Dependents",
      "type": "number",
      "required": true,
      "placeholder": "How many people depend on your income?",
      "validation": {
        "min": 0,
        "max": 10,
        "errorMessage": "Number of dependents must be between 0 and 10"
      }
    }
  ]
}
```

---

## 5. Controller Implementation

### 5.1 Main AI ChatBot Controller

```dart
class AIChatbotController extends GetxController {
  static AIChatbotController get to => Get.find();

  // Services
  late final GeminiSuggestionService _suggestionService;
  late final FormGenerationService _formService;
  late final PlanComputationService _computationService;

  // State management
  final conversationState = ConversationState.listening.obs;
  final messages = <ChatMessage>[].obs;
  final currentFormSchema = Rxn<FormSchema>();
  final collectedData = <String, dynamic>{}.obs;
  final isProcessing = false.obs;
  final suggestions = <String>[].obs;

  // Controllers
  final textController = TextEditingController();

  @override
  void onInit() {
    super.onInit();
    _initializeServices();
    _initializeConversation();
  }

  void _initializeServices() {
    _suggestionService = GeminiSuggestionService();
    _formService = FormGenerationService();
    _computationService = PlanComputationService();
  }

  void _initializeConversation() {
    _addBotMessage(
      "Hi! I'm your financial planning assistant. I can help you with retirement planning, emergency funds, debt management, and investment strategies. What would you like to explore today?"
    );
  }

  // Main conversation flow handler
  Future<void> handleUserInput(String input) async {
    if (CommonUtils.checkIfBlank(input)) return;

    _addUserMessage(input);

    switch (conversationState.value) {
      case ConversationState.listening:
        await _handleListeningState(input);
        break;
      case ConversationState.awaitSelection:
        await _handleSelectionState(input);
        break;
      case ConversationState.formFilling:
        await _handleFormSubmission(input);
        break;
      default:
        break;
    }
  }

  Future<void> _handleListeningState(String input) async {
    try {
      isProcessing.value = true;
      conversationState.value = ConversationState.suggesting;

      final generatedSuggestions = await _suggestionService.generateSuggestions(input);
      suggestions.assignAll(generatedSuggestions);

      _addBotMessage(
        "I understand you're interested in financial planning. Here are some specific areas I can help you with:",
        type: MessageType.options,
        options: generatedSuggestions.map((s) => ChatOption(text: s)).toList(),
      );

      conversationState.value = ConversationState.awaitSelection;
    } catch (e) {
      _handleError(e);
    } finally {
      isProcessing.value = false;
    }
  }

  Future<void> _handleSelectionState(String selectedOption) async {
    try {
      isProcessing.value = true;
      conversationState.value = ConversationState.formFilling;

      final schema = await _formService.generateFormSchema(selectedOption);
      currentFormSchema.value = schema;

      _addBotMessage(
        "Great choice! Let me gather some information to provide you with personalized recommendations. Please fill out this form:"
      );

    } catch (e) {
      _handleError(e);
    } finally {
      isProcessing.value = false;
    }
  }

  Future<void> handleFormSubmission(Map<String, dynamic> formData) async {
    try {
      isProcessing.value = true;
      conversationState.value = ConversationState.processingPlan;

      // Store collected data
      collectedData.addAll(formData);

      _addUserMessage("Form submitted successfully");
      _addBotMessage("Thank you! Let me analyze your information and create a personalized plan...");

      // Compute financial plan
      final plan = await _computationService.computePlan(collectedData);

      conversationState.value = ConversationState.renderResults;

      _addBotMessage(
        "Here's your personalized financial plan:",
        type: MessageType.result,
        resultData: plan.toJson(),
      );

      // Reset for next conversation
      await Future.delayed(Duration(seconds: 2));
      _resetConversation();

    } catch (e) {
      _handleError(e);
    } finally {
      isProcessing.value = false;
    }
  }

  void _addUserMessage(String text) {
    messages.add(ChatMessage(text: text, isBot: false));
  }

  void _addBotMessage(String text, {MessageType type = MessageType.text, List<ChatOption>? options, Map<String, dynamic>? resultData}) {
    messages.add(ChatMessage(
      text: text,
      isBot: true,
      type: type,
      options: options,
      resultData: resultData,
    ));
  }

  void _handleError(dynamic error) {
    CommonUtils.showCommonDialog('Error', 'Something went wrong: $error');
    conversationState.value = ConversationState.listening;
  }

  void _resetConversation() {
    conversationState.value = ConversationState.listening;
    currentFormSchema.value = null;
    collectedData.clear();
    _addBotMessage("Is there anything else I can help you with today?");
  }

  @override
  void onClose() {
    textController.dispose();
    super.onClose();
  }
}
```

---

## 6. Service Implementations

### 6.1 Gemini Suggestion Service

```dart
class GeminiSuggestionService {
  late final FirebaseFirestore _firestore;
  late final GenerativeModel _model;

  GeminiSuggestionService() {
    _initializeFirebase();
  }

  void _initializeFirebase() {
    _firestore = FirebaseFirestore.instance;
    _model = FirebaseAI.instance.generativeModel(
      modelName: 'gemini-2.0-flash-exp',
    );
  }

  Future<List<String>> generateSuggestions(String userInput) async {
    try {
      final prompt = _buildSuggestionPrompt(userInput);

      final response = await _model.generateContent([
        Content.text(prompt),
      ]);

      return _parseSuggestionResponse(response.text ?? '');
    } catch (e) {
      CommonUtils.printLog('Error generating suggestions: $e');
      return _getFallbackSuggestions();
    }
  }

  String _buildSuggestionPrompt(String userInput) {
    return '''
You are FinBuddy, a friendly financial expert assistant for GoalX app.
When users provide input about their financial concerns, generate exactly 5 relevant question-style suggestions.

User input: "$userInput"

Return ONLY a JSON array of 5 question suggestions. Each suggestion should be a clear, actionable question that leads to specific financial planning.

Example format:
["How much should I save for retirement?", "What's the ideal emergency fund size?", "How can I pay off my debt faster?", "What investment strategy suits my risk tolerance?", "When can I achieve financial independence?"]

Focus on these categories:
- Retirement Planning & FIRE
- Emergency Fund Planning
- Debt Management & Loan Prepayment
- Investment Strategy & Portfolio
- Savings Goals & Budgeting

Return only the JSON array, no other text.
''';
  }

  List<String> _parseSuggestionResponse(String response) {
    try {
      final cleanResponse = response.trim();
      final jsonData = jsonDecode(cleanResponse);

      if (jsonData is List) {
        return jsonData.cast<String>().take(5).toList();
      }
    } catch (e) {
      CommonUtils.printLog('Error parsing suggestion response: $e');
    }

    return _getFallbackSuggestions();
  }

  List<String> _getFallbackSuggestions() {
    return [
      "How much should I save for retirement?",
      "What's the ideal emergency fund for my situation?",
      "How can I optimize my investment portfolio?",
      "When can I achieve financial independence?",
      "What's the best strategy to pay off my loans?"
    ];
  }
}
```

### 6.2 Form Generation Service

```dart
class FormGenerationService {
  static final Map<String, FormSchema> _predefinedSchemas = {
    'retirement': _retirementSchema,
    'emergency': _emergencyFundSchema,
    'investment': _investmentSchema,
    'debt': _debtManagementSchema,
    'fire': _fireCalculationSchema,
  };

  Future<FormSchema> generateFormSchema(String questionContext) async {
    try {
      // Use keyword matching to determine appropriate schema
      final schemaKey = _determineSchemaType(questionContext);

      if (_predefinedSchemas.containsKey(schemaKey)) {
        return _predefinedSchemas[schemaKey]!;
      }

      // Fallback to basic financial assessment
      return _basicFinancialSchema;
    } catch (e) {
      CommonUtils.printLog('Error generating form schema: $e');
      return _basicFinancialSchema;
    }
  }

  String _determineSchemaType(String context) {
    final lowerContext = context.toLowerCase();

    if (lowerContext.contains('retirement') || lowerContext.contains('retire')) {
      return 'retirement';
    } else if (lowerContext.contains('emergency') || lowerContext.contains('fund')) {
      return 'emergency';
    } else if (lowerContext.contains('investment') || lowerContext.contains('portfolio')) {
      return 'investment';
    } else if (lowerContext.contains('debt') || lowerContext.contains('loan')) {
      return 'debt';
    } else if (lowerContext.contains('fire') || lowerContext.contains('independence')) {
      return 'fire';
    }

    return 'basic';
  }

  static final FormSchema _retirementSchema = FormSchema(
    id: 'retirement_planning',
    title: 'Retirement Planning Assessment',
    fields: [
      FormField(
        id: 'current_age',
        label: 'Current Age',
        type: FieldType.number,
        required: true,
        placeholder: 'Enter your current age',
        validation: {'min': 18, 'max': 80},
      ),
      FormField(
        id: 'retirement_age',
        label: 'Target Retirement Age',
        type: FieldType.number,
        required: true,
        placeholder: 'When do you want to retire?',
        validation: {'min': 40, 'max': 75},
      ),
      FormField(
        id: 'current_savings',
        label: 'Current Total Savings (₹)',
        type: FieldType.currency,
        required: true,
        placeholder: 'Enter your total savings',
        validation: {'min': 0},
      ),
      FormField(
        id: 'monthly_income',
        label: 'Monthly Income (₹)',
        type: FieldType.currency,
        required: true,
        placeholder: 'Enter your monthly income',
        validation: {'min': 1000},
      ),
      FormField(
        id: 'monthly_expenses',
        label: 'Monthly Expenses (₹)',
        type: FieldType.currency,
        required: true,
        placeholder: 'Enter your monthly expenses',
        validation: {'min': 0},
      ),
    ],
  );

  // Additional schemas would be defined similarly...
  static final FormSchema _basicFinancialSchema = FormSchema(
    id: 'basic_financial',
    title: 'Basic Financial Assessment',
    fields: [
      FormField(
        id: 'age',
        label: 'Age',
        type: FieldType.number,
        required: true,
        validation: {'min': 18, 'max': 100},
      ),
      FormField(
        id: 'income',
        label: 'Monthly Income (₹)',
        type: FieldType.currency,
        required: true,
        validation: {'min': 0},
      ),
    ],
  );
}
```

### 6.3 Plan Computation Service

```dart
class PlanComputationService {
  Future<FinancialPlan> computePlan(Map<String, dynamic> userData) async {
    try {
      // Determine plan type based on collected data
      if (userData.containsKey('retirement_age')) {
        return _computeRetirementPlan(userData);
      } else if (userData.containsKey('monthly_expenses')) {
        return _computeEmergencyFundPlan(userData);
      }

      return _computeBasicPlan(userData);
    } catch (e) {
      CommonUtils.printLog('Error computing plan: $e');
      throw Exception('Failed to compute financial plan: $e');
    }
  }

  FinancialPlan _computeRetirementPlan(Map<String, dynamic> data) {
    final currentAge = CommonUtils.getInt(data['current_age'].toString());
    final retirementAge = CommonUtils.getInt(data['retirement_age'].toString());
    final currentSavings = CommonUtils.getDouble(data['current_savings'].toString());
    final monthlyIncome = CommonUtils.getDouble(data['monthly_income'].toString());
    final monthlyExpenses = CommonUtils.getDouble(data['monthly_expenses'].toString());

    final yearsToRetirement = retirementAge - currentAge;
    final monthlySavings = monthlyIncome - monthlyExpenses;

    // Using 8% annual return assumption
    final annualReturn = 0.08;
    final monthlyReturn = annualReturn / 12;
    final totalMonths = yearsToRetirement * 12;

    // Future value calculation
    final futureValue = currentSavings * pow(1 + annualReturn, yearsToRetirement) +
        monthlySavings * (pow(1 + monthlyReturn, totalMonths) - 1) / monthlyReturn;

    // 4% withdrawal rule for retirement
    final monthlyRetirementIncome = (futureValue * 0.04) / 12;

    return FinancialPlan(
      planType: PlanType.retirement,
      title: 'Your Retirement Plan',
      summary: 'Based on your inputs, here\'s your personalized retirement strategy.',
      projections: {
        'years_to_retirement': yearsToRetirement,
        'projected_retirement_corpus': futureValue,
        'monthly_retirement_income': monthlyRetirementIncome,
        'current_monthly_savings': monthlySavings,
      },
      recommendations: _generateRetirementRecommendations(data, futureValue, monthlySavings),
      charts: _generateRetirementCharts(currentSavings, monthlySavings, yearsToRetirement),
    );
  }

  List<String> _generateRetirementRecommendations(Map<String, dynamic> data, double futureValue, double monthlySavings) {
    List<String> recommendations = [];

    if (monthlySavings < 5000) {
      recommendations.add('Consider increasing your monthly savings rate to at least ₹5,000');
    }

    if (futureValue < 1000000) {
      recommendations.add('Your projected corpus may not be sufficient. Consider extending your working years or increasing savings');
    }

    recommendations.addAll([
      'Invest in a diversified portfolio of equity mutual funds for long-term growth',
      'Consider SIPs (Systematic Investment Plans) for disciplined investing',
      'Review and rebalance your portfolio annually',
      'Take advantage of tax-saving instruments like ELSS and PPF',
    ]);

    return recommendations;
  }

  Map<String, dynamic> _generateRetirementCharts(double currentSavings, double monthlySavings, int years) {
    List<Map<String, dynamic>> projectionData = [];
    double runningTotal = currentSavings;

    for (int year = 1; year <= years; year++) {
      runningTotal = runningTotal * 1.08 + (monthlySavings * 12);
      projectionData.add({
        'year': year,
        'amount': runningTotal.round(),
      });
    }

    return {
      'growth_projection': projectionData,
      'chart_type': 'line',
      'x_axis': 'Years',
      'y_axis': 'Corpus Amount (₹)',
    };
  }

  // Additional computation methods for other plan types...
}
```

---

## 7. Prompt Templates

### 7.1 Suggestion Engine Prompt

```dart
class PromptTemplates {
  static String suggestionPrompt(String userInput) => '''
You are FinBuddy, a financial planning assistant for GoalX app. Generate exactly 5 relevant question-style suggestions based on user input.

User Query: "$userInput"

Categories to focus on:
1. Retirement Planning & FIRE (Financial Independence, Retire Early)
2. Emergency Fund Planning
3. Debt Management & Loan Prepayment
4. Investment Strategy & Portfolio Allocation
5. Savings Goals & Budget Planning

Rules:
- Return only a JSON array of 5 strings
- Each string should be a clear, actionable question
- Questions should lead to data collection for personalized advice
- Focus on Indian financial context (₹, Indian investments)
- Keep questions concise but specific

Example output:
["How much should I save monthly for retirement?", "What's the ideal emergency fund for my expenses?", "Which mutual funds suit my risk profile?", "How can I achieve FIRE by age 40?", "What's the fastest way to clear my home loan?"]

Return only the JSON array:
''';

  static String formGenerationPrompt(String questionContext) => '''
You are FinBuddy's form generator. Create a JSON schema for collecting user data based on the selected question.

Selected Question: "$questionContext"

Generate a form schema with these field types:
- text: For text inputs
- number: For numeric values
- currency: For monetary amounts
- date: For date selection
- dropdown: For predefined options
- slider: For range values

Required JSON structure:
{
  "id": "unique_form_id",
  "title": "Form Title",
  "fields": [
    {
      "id": "field_id",
      "label": "Field Label",
      "type": "field_type",
      "required": true/false,
      "placeholder": "Placeholder text",
      "validation": {
        "min": 0,
        "max": 100,
        "errorMessage": "Error message"
      }
    }
  ]
}

Focus on collecting essential data for financial calculations. Include validation rules for data quality.

Return only the JSON schema:
''';

  static String planComputationPrompt(Map<String, dynamic> userData) => '''
You are FinBuddy's financial computation engine. Analyze the user data and provide a structured financial plan.

User Data: ${jsonEncode(userData)}

Generate a comprehensive financial plan including:
1. Current financial health assessment
2. Goal-specific calculations and projections
3. Actionable recommendations
4. Risk analysis and mitigation strategies
5. Timeline and milestones

Return a JSON response with this structure:
{
  "plan_type": "retirement/emergency/investment/debt",
  "title": "Plan Title",
  "summary": "Brief overview",
  "key_metrics": {
    "metric_name": "calculated_value"
  },
  "projections": {
    "projection_name": "calculated_value"
  },
  "recommendations": [
    "Actionable recommendation 1",
    "Actionable recommendation 2"
  ],
  "timeline": [
    {
      "milestone": "Milestone description",
      "target_date": "YYYY-MM-DD",
      "required_action": "Action needed"
    }
  ],
  "risk_factors": [
    "Risk factor 1",
    "Risk factor 2"
  ]
}

Use Indian financial context (₹, SIP, PPF, ELSS, etc.). Base calculations on realistic return rates and inflation.

Return only the JSON plan:
''';
}
```

---

## 8. UI Implementation

### 8.1 Chat Interface Widget

```dart
class ChatInterface extends StatelessWidget {
  final AIChatbotController controller = Get.find();

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Expanded(
          child: Obx(() => ListView.builder(
            itemCount: controller.messages.length,
            itemBuilder: (context, index) {
              final message = controller.messages[index];
              return ChatBubbleWidget(message: message);
            },
          )),
        ),
        _buildInputArea(context),
      ],
    );
  }

  Widget _buildInputArea(BuildContext context) {
    return Container(
      padding: EdgeInsets.all(16),
      child: Obx(() {
        switch (controller.conversationState.value) {
          case ConversationState.listening:
            return _buildTextInput();
          case ConversationState.awaitSelection:
            return _buildSuggestionChips();
          case ConversationState.formFilling:
            return _buildDynamicForm();
          default:
            return SizedBox.shrink();
        }
      }),
    );
  }

  Widget _buildTextInput() {
    return Row(
      children: [
        Expanded(
          child: TextField(
            controller: controller.textController,
            decoration: InputDecoration(
              hintText: 'Ask me anything about financial planning...',
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(25),
              ),
            ),
            onSubmitted: controller.handleUserInput,
          ),
        ),
        SizedBox(width: 8),
        FloatingActionButton(
          mini: true,
          onPressed: () => controller.handleUserInput(controller.textController.text),
          child: Icon(Icons.send),
        ),
      ],
    );
  }

  Widget _buildSuggestionChips() {
    return Wrap(
      spacing: 8,
      children: controller.suggestions.map((suggestion) =>
        ChatOptionButton(
          text: suggestion,
          onTap: () => controller.handleUserInput(suggestion),
        ),
      ).toList(),
    );
  }

  Widget _buildDynamicForm() {
    return Obx(() {
      final schema = controller.currentFormSchema.value;
      if (schema == null) return SizedBox.shrink();

      return DynamicFormWidget(
        schema: schema,
        onSubmit: controller.handleFormSubmission,
      );
    });
  }
}
```

### 8.2 Dynamic Form Widget

```dart
class DynamicFormWidget extends StatefulWidget {
  final FormSchema schema;
  final Function(Map<String, dynamic>) onSubmit;

  const DynamicFormWidget({
    Key? key,
    required this.schema,
    required this.onSubmit,
  }) : super(key: key);

  @override
  _DynamicFormWidgetState createState() => _DynamicFormWidgetState();
}

class _DynamicFormWidgetState extends State<DynamicFormWidget> {
  final _formKey = GlobalKey<FormState>();
  final Map<String, dynamic> _formData = {};

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: EdgeInsets.all(16),
        child: Form(
          key: _formKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.schema.title,
                style: TextStyleManager.titleStyle(context),
              ),
              SizedBox(height: 16),
              ...widget.schema.fields.map(_buildFormField),
              SizedBox(height: 20),
              ElevatedButton(
                onPressed: _submitForm,
                style: ElevatedButton.styleFrom(
                  minimumSize: Size(double.infinity, 50),
                ),
                child: Text('Submit'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFormField(FormField field) {
    switch (field.type) {
      case FieldType.text:
        return _buildTextField(field);
      case FieldType.number:
      case FieldType.currency:
        return _buildNumberField(field);
      case FieldType.date:
        return _buildDateField(field);
      case FieldType.dropdown:
        return _buildDropdownField(field);
      case FieldType.slider:
        return _buildSliderField(field);
      default:
        return _buildTextField(field);
    }
  }

  Widget _buildTextField(FormField field) {
    return Padding(
      padding: EdgeInsets.only(bottom: 16),
      child: TextFormField(
        decoration: InputDecoration(
          labelText: field.label,
          hintText: field.placeholder,
          border: OutlineInputBorder(),
        ),
        validator: (value) => _validateField(field, value),
        onSaved: (value) => _formData[field.id] = value,
      ),
    );
  }

  Widget _buildNumberField(FormField field) {
    return Padding(
      padding: EdgeInsets.only(bottom: 16),
      child: TextFormField(
        decoration: InputDecoration(
          labelText: field.label,
          hintText: field.placeholder,
          border: OutlineInputBorder(),
          prefixText: field.type == FieldType.currency ? '₹ ' : null,
        ),
        keyboardType: TextInputType.number,
        validator: (value) => _validateField(field, value),
        onSaved: (value) => _formData[field.id] = CommonUtils.getDouble(value),
      ),
    );
  }

  String? _validateField(FormField field, String? value) {
    if (field.required && CommonUtils.checkIfBlank(value)) {
      return '${field.label} is required';
    }

    if (field.validation.isNotEmpty && value != null) {
      final min = field.validation['min'];
      final max = field.validation['max'];

      if (min != null || max != null) {
        final numValue = double.tryParse(value);
        if (numValue != null) {
          if (min != null && numValue < min) {
            return '${field.label} must be at least $min';
          }
          if (max != null && numValue > max) {
            return '${field.label} must be at most $max';
          }
        }
      }
    }

    return null;
  }

  void _submitForm() {
    if (_formKey.currentState!.validate()) {
      _formKey.currentState!.save();
      widget.onSubmit(_formData);
    }
  }
}
```

---

## 9. Integration with GoalX Architecture

### 9.1 App Binding Update

```dart
// Add to lib/binding/app_binding.dart
class AppBinding extends Bindings {
  @override
  Future<void> dependencies() async {
    // Existing controllers...

    // AI ChatBot controllers
    Get.put<AIChatbotController>(AIChatbotController(), permanent: false);
    Get.put<ConversationStateController>(ConversationStateController(), permanent: false);
    Get.put<FormGeneratorController>(FormGeneratorController(), permanent: false);
  }
}
```

### 9.2 Navigation Integration

```dart
// Add to existing navigation system
GetPage(
  name: '/ai-chatbot',
  page: () => const AIChatbotScreen(),
  binding: BindingsBuilder(() {
    Get.lazyPut(() => AIChatbotController());
  }),
),
```

---

## 10. Testing Strategy

### 10.1 Unit Tests

```dart
// test/modules/ai_chatbot/controllers/ai_chatbot_controller_test.dart
void main() {
  group('AIChatbotController', () {
    late AIChatbotController controller;

    setUp(() {
      Get.testMode = true;
      controller = AIChatbotController();
    });

    tearDown(() {
      Get.reset();
    });

    test('should initialize with listening state', () {
      expect(controller.conversationState.value, ConversationState.listening);
    });

    test('should handle user input and transition states', () async {
      await controller.handleUserInput('Help me plan retirement');
      expect(controller.conversationState.value, ConversationState.suggesting);
    });
  });
}
```

---

## 11. Deployment Checklist

- [ ] Firebase GenAI API configured and tested
- [ ] Hive schemas updated with conversation entities
- [ ] GetStorage keys added for conversation persistence
- [ ] Error handling and fallback mechanisms implemented
- [ ] UI components tested across different screen sizes
- [ ] Accessibility features implemented
- [ ] Performance optimization completed
- [ ] Security review for data handling
- [ ] Unit and integration tests passing
- [ ] Documentation updated

---

## 12. Future Enhancements

1. **Voice Interface**: Add speech-to-text and text-to-speech capabilities
2. **Multi-language Support**: Extend prompts and UI for regional languages
3. **Advanced Analytics**: User behavior tracking and conversation analytics
4. **Integration with External APIs**: Real-time market data and rates
5. **Personalization**: Learning from user preferences and past conversations
6. **Export Capabilities**: PDF reports and plan sharing
7. **Reminder System**: Follow-up notifications for plan milestones

---

> **Note**: This module follows GoalX architecture patterns using GetX for state management, Hive for data persistence, and Firebase for AI capabilities. All components are designed to integrate seamlessly with the existing codebase while maintaining code quality and performance standards.

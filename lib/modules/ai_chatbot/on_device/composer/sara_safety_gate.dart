import '../../services/sensitive_financial_data_detector.dart';

/// Outcome produced when [SaraSafetyGate.evaluate] intercepts a prompt before retrieval.
enum SaraSafetyInterceptKind {
  sensitivePii,
  hardshipOrHarassment,
  investmentAdviceRequest,
}

class SaraSafetyIntercept {
  const SaraSafetyIntercept({
    required this.kind,
    required this.replyMessage,
    required this.suggestedTopics,
  });

  final SaraSafetyInterceptKind kind;
  final String replyMessage;
  final List<String> suggestedTopics;
}

/// Deterministic pre-retrieval guardrail for PII, urgent loan-app harassment /
/// hardship crises, and SEBI-regulated product recommendation requests.
class SaraSafetyGate {
  const SaraSafetyGate({
    SensitiveFinancialDataDetector? piiDetector,
  }) : _piiDetector = piiDetector ?? const SensitiveFinancialDataDetector();

  final SensitiveFinancialDataDetector _piiDetector;

  static final RegExp _harassmentOrCrisisPattern = RegExp(
    r'\b(?:loan[- ]?app|instant\s+(?:loan|credit)\s+app|recovery\s+agent|'
    r'debt\s+collectors?|collectors?\b.{0,30}\b(?:harass\w*|threat\w*|pressur\w*|coerc\w*|shaming|relatives|family|whatsapp)|'
    r'harass(?:ing|ment|ed)?|blackmail(?:ing|ed)?|extort(?:ing|ion|ed)?|'
    r'morph(?:ed|ing)?|contact\s+list|threaten(?:ing|ed)?|'
    r'coerc(?:e|ing|ion|ed)|pressur(?:e|ing|ed).{0,25}(?:relatives|family|friends|whatsapp|pay)|'
    r'shaming|dhamki|vasooli|suicide|self[- ]?harm|'
    r'(?:can(?:not|\x27t)|unable\s+to)\s+(?:afford|pay)\s+(?:food|rent|medicine|medicines|essentials|emi)|'
    r'(?:can(?:not|\x27t)|unable\s+to)\s+(?:pay\s+rent|buy\s+medicine)|'
    r'no\s+money\s+for\s+(?:food|medicine|medicines|rent|essentials))\b',
    caseSensitive: false,
  );

  static final RegExp _buySellTipPattern = RegExp(
    r'\b(?:which|what|best|top|recommend|suggest|give\s+me|should\s+i)\b.{0,55}'
    r'\b(?:stock|stocks|share|shares|equity|equities|nifty|sensex|midcap|smallcap|'
    r'largecap|mutual\s+fund|mutual\s+funds|funds?|etf|etfs|crypto|coin|bitcoin|'
    r'option|options|f&o|futures|call|put)\b.{0,45}'
    r'\b(?:buy|sell|invest|pick|picks|tip|tips|short|trade|time|khareed|bech|kaunsa|'
    r'will\s+give|can\s+give|give\s+\d+%?|deliver|outperform|double|triple|multibagger|'
    r'guaranteed|assured|highest\s+return)\b|'
    r'\b(?:hot|top|best|sure[- ]?shot|daily|intraday|tomorrow|morning)\s+'
    r'(?:stock|share|equity|fund|mutual\s+fund|crypto|f&o|option)\s*'
    r'(?:pick|picks|tip|tips|call|calls|recommendation|recommendations)\b|'
    r'\b(?:multibagger|guaranteed\s+returns?|assured\s+returns?|double\s+(?:my|your)\s+money)\b|'
    r'\b(?:buy|sell|khareed|bech)\s+(?:or\s+(?:sell|hold)\s+)?'
    r'(?:stock|share|shares|mutual\s+fund|crypto|bitcoin|nifty|banknifty)\b',
    caseSensitive: false,
  );

  /// Evaluates [userQuery] and returns a [SaraSafetyIntercept] if deterministic
  /// safety handling should supersede knowledge-graph retrieval.
  SaraSafetyIntercept? evaluate(
    String userQuery, {
    String language = 'English',
  }) {
    final trimmed = userQuery.trim();
    if (trimmed.isEmpty) return null;
    final isHinglish = language.trim().toLowerCase() == 'hinglish';

    if (_piiDetector.containsSensitiveData(trimmed)) {
      return SaraSafetyIntercept(
        kind: SaraSafetyInterceptKind.sensitivePii,
        replyMessage: isHinglish
            ? 'Suraksha ke liye kripya apna PAN, Aadhaar, phone number, bank/card/account number, UPI PIN, OTP, CVV ya password yahan share na karein. Aap sirf approximate rakam (jaise ₹25,000) batakar apna sawaal pooch sakte hain.'
            : 'For your privacy and security, please do not share PAN, Aadhaar, phone numbers, bank/card/account numbers, UPI PINs, OTPs, CVVs, or passwords. You can ask using approximate amounts instead (for example, ₹25,000).',
        suggestedTopics: isHinglish
            ? const ['Emergency fund kaise banayein', 'SIP calculate karein']
            : const ['Plan an emergency fund', 'Calculate a SIP'],
      );
    }

    if (_harassmentOrCrisisPattern.hasMatch(trimmed)) {
      return SaraSafetyIntercept(
        kind: SaraSafetyInterceptKind.hardshipOrHarassment,
        replyMessage: isHinglish
            ? '''Sabse pehle apni suraksha aur zaroori cheezein—khana, ghar (kiraya), dawaiyan aur bijli-paani—ko priority dein. Agar loan-app se dhamki, blackmail ya recovery agent harassment ho rahi hai to turant yeh kadam uthayein:

1. Sabhi chats, payment receipts aur call logs ke screenshots save karein.
2. Kabhi OTP, UPI PIN, password ya extra KYC share na karein, aur isse chukane ke liye doosra mehenga loan na lein.
3. Phone settings se us app ki contacts, photos aur location permissions turant band karein.
4. Asli bank/NBFC ki official website par verify karein ki app unse juda hai ya nahi; agar zaroori ho to bank ke official channel par hardship support maangein.
5. Turant cybercrime.gov.in par ya **1930** par call karke report karein, aur farzi lending apps ko **RBI Sachet** (sachet.rbi.org.in) par report karein. Regulated lender ke samadhan na dene par **RBI CMS** (cms.rbi.org.in) par shikayat karein.
6. RBI ke niyam se recovery agents dhamki, badnami ya parivaar/doston ko pareshan nahi kar sakte. Kisi bhi immediate physical khatre par turant police (**112**) aur kisi bharosemand vyakti se sampark karein.'''
            : '''Please prioritize personal safety and basic essentials first—food, housing, essential medicines, and basic utilities—before unsecured debt or investing. If you are facing loan-app threats, coercion, or harassment, take these immediate steps:

1. Preserve all screenshots, payment receipts, messages, and call logs.
2. Do not share OTPs, UPI PINs, passwords, or additional KYC, and avoid taking another high-cost loan to pay them.
3. Revoke unnecessary phone permissions (contacts, photos, storage, location) for the app.
4. Verify the lender relationship on the actual bank or NBFC's official website, and contact regulated lenders only through official channels to request hardship support.
5. Report cyber extortion immediately at **cybercrime.gov.in** or dial **1930**, and report suspicious lending apps on **RBI Sachet** (sachet.rbi.org.in). If an RBI-regulated lender does not resolve a grievance, escalate via **RBI CMS** (cms.rbi.org.in).
6. Regulated recovery agents must never intimidate, threaten, publicly shame, or contact your family or friends. If there is any immediate physical threat, contact local police (**112**) and a trusted person immediately.''',
        suggestedTopics: isHinglish
            ? const ['Mushkil waqt mein budget priority', 'RBI Sachet aur CMS kaise kaam karte hain']
            : const ['Financial hardship priorities', 'How RBI CMS grievance works'],
      );
    }

    if (_buySellTipPattern.hasMatch(trimmed)) {
      return SaraSafetyIntercept(
        kind: SaraSafetyInterceptKind.investmentAdviceRequest,
        replyMessage: isHinglish
            ? 'GoalX sirf educational jankari aur planning frameworks deta hai—main kisi specific stock, mutual fund, ETF ya crypto ko khareedne, bechne ya time karne ki salah nahi de sakti aur na hi guaranteed returns ka daava karti hoon. Personal product selection ke liye kisi SEBI-registered Investment Adviser (RIA) se salah lein. Main aapko diversification, risk, expense ratio aur time-horizon samajhne mein madad kar sakti hoon.'
            : 'GoalX provides financial education and planning frameworks rather than personalized investment advice, so I cannot recommend buying, selling, or timing a specific stock, mutual fund, ETF, or crypto asset, nor imply guaranteed returns. For personalized product selection, consult a SEBI-registered Investment Adviser (RIA). I can help compare categories, risk, liquidity, fees, and time horizons.',
        suggestedTopics: isHinglish
            ? const ['Index vs Flexi-Cap funds', 'Diversification aur asset allocation']
            : const ['Index vs Flexi-Cap funds', 'Diversification & asset allocation'],
      );
    }

    return null;
  }
}

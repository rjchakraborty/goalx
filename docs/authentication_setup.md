# Authentication Setup Guide

Complete setup guide for Google Sign In and Apple Sign In in GoalX Flutter app.

## 📋 Overview

- **Package IDs**: `com.goal.finance` (iOS Bundle ID & Android Package)
- **Apple Service ID**: `com.goal.finance.signin`
- **Auth Methods**: Anonymous (Guest), Google Sign In, Apple Sign In
- **Account Linking**: Guest accounts can upgrade to authenticated accounts

## 🚀 Quick Setup Commands

```bash
# 1. Install dependencies
flutter pub get

# 2. Get SHA-1 fingerprint for Android Google Sign In
cd android && ./gradlew signingReport && cd ..

# 3. Open iOS project for Apple Sign In capability
open ios/Runner.xcworkspace
```

## 🔧 Platform Configuration

### Google Cloud Console Setup
1. Visit [Google Cloud Console](https://console.cloud.google.com/)
2. Select your Firebase project
3. **Enable Google Sign-In API**
4. **Create OAuth 2.0 Credentials**:
   - **Android**: Package `com.goal.finance` + SHA-1 fingerprint
   - **iOS**: Bundle ID `com.goal.finance`

### Apple Developer Portal Setup
1. Visit [Apple Developer Portal](https://developer.apple.com/account/)
2. **Enable "Sign In with Apple"** for App ID `com.goal.finance`
3. **Create Service ID**: `com.goal.finance.signin`
4. **Generate AuthKey** (.p8 file) - keep secure!

### Firebase Console Configuration
1. Visit [Firebase Console](https://console.firebase.google.com/)
2. **Authentication → Sign-in method**
3. **Enable Google** (use OAuth client IDs)
4. **Enable Apple** (use Service ID + AuthKey)
5. **Enable Anonymous** authentication

### iOS Xcode Configuration
1. Open `ios/Runner.xcworkspace`
2. **Runner target → Signing & Capabilities**
3. **Add "Sign In with Apple" capability**
4. Verify Bundle ID is `com.goal.finance`

## 🧪 Testing

```bash
# Test on platforms
flutter run -d ios
flutter run -d android

# Build for production
flutter build ios
flutter build apk
```

## 🔑 Key Implementation Files

- `lib/firebase/firebase_controller.dart` - Authentication logic
- `lib/screens/auth_screen.dart` - UI with sign-in options  
- `lib/models/user_profile.dart` - User data model
- `lib/controllers/home_controller.dart` - User state management

## ⚡ Authentication Flow

1. **Guest Mode**: Anonymous auth (works immediately)
2. **Google Sign In**: Cross-platform OAuth flow
3. **Apple Sign In**: iOS/macOS only (iOS 13+, requires physical device)
4. **Account Linking**: Anonymous → Authenticated seamlessly

## 🚨 Common Issues

- **Google "Invalid client"**: Check package name & SHA-1 fingerprint
- **Apple "Not available"**: iOS 13+ required, test on real device
- **Firebase "Provider not enabled"**: Enable in Firebase Console

## 🔒 Security Notes

- Never commit OAuth secrets to Git
- Keep Apple AuthKey (.p8) file secure
- Test account linking thoroughly
- Implement proper sign-out flows 
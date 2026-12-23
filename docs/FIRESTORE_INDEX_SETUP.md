# Firestore Index Deployment Guide

## Overview

This guide explains how to deploy Firestore composite indexes required for the AI Chatbot conversation queries.

## Required Index

The app requires a composite index on the `conversations` subcollection to support filtering by `isArchived` and ordering by `updatedAt`.

**Index Configuration:**

- Collection: `conversations` (subcollection under `users/{userId}`)
- Fields:
  - `isArchived` (ASC)
  - `updatedAt` (DESC)

## Deployment Methods

### Method 1: Firebase CLI (Recommended)

Deploy the index configuration using Firebase CLI:

```bash
# Ensure you're logged in to Firebase
firebase login

# Deploy only the Firestore indexes
firebase deploy --only firestore:indexes

# Or deploy both rules and indexes
firebase deploy --only firestore
```

**Note:** The first time you deploy indexes, it may take several minutes for Firebase to build them. You'll see a status message with a link to monitor progress.

### Method 2: Firebase Console (Manual)

If you encounter the index error, Firebase provides a direct link:

1. Click the URL in the error message (or go to Firebase Console > Firestore > Indexes)
2. Click the link provided in the error:
   ```
   https://console.firebase.google.com/v1/r/project/YOUR_FIREBASE_PROJECT_ID/firestore/indexes?create_composite=...
   ```
3. Review the index configuration
4. Click "Create Index"
5. Wait for the index to build (typically 2-10 minutes)

### Method 3: Using firebase.json

The project is already configured to use `firestore.indexes.json` via `firebase.json`:

```json
{
  "firestore": {
    "rules": "firestore.rules",
    "indexes": "firestore.indexes.json"
  }
}
```

Just run `firebase deploy --only firestore:indexes` to apply.

## Verification

### Check Index Status

1. Go to Firebase Console > Firestore > Indexes
2. Verify the `conversations` index shows status: "Enabled" (green checkmark)
3. You should see:
   - Collection ID: `conversations`
   - Fields indexed: `isArchived` (Ascending), `updatedAt` (Descending)
   - Status: Enabled

### Test in App

1. Open the AI Chatbot screen
2. Create a conversation
3. The conversation list should load without errors
4. Check logs - should not see "failed-precondition" errors

## Troubleshooting

### Error: "The query requires an index"

**Solution:** Deploy the indexes using one of the methods above.

### Error: "Index creation failed"

**Possible causes:**

- Firestore is still building the index (wait a few minutes)
- Insufficient permissions (ensure you're logged in as project owner)
- Invalid index configuration (verify `firestore.indexes.json` syntax)

**Solution:**

```bash
# Check deployment status
firebase deploy --only firestore:indexes --debug

# Or create manually via console
```

### Index Takes Too Long to Build

**Normal behavior:**

- Small datasets: 1-2 minutes
- Large datasets: 5-15 minutes
- Very large datasets: up to 1 hour

**Tip:** You can continue using other features while the index builds. The specific query will work once indexing completes.

## Related Files

- `/firestore.indexes.json` - Index definitions
- `/firebase.json` - Firebase project configuration
- `/lib/modules/ai_chatbot/services/conversation_firebase_service.dart` - Service using the indexed query
- `/lib/modules/ai_chatbot/controllers/conversation_list_controller.dart` - Controller handling stream errors

## Additional Resources

- [Firestore Index Management](https://firebase.google.com/docs/firestore/query-data/indexing)
- [Firebase CLI Reference](https://firebase.google.com/docs/cli)
- [Composite Index Best Practices](https://firebase.google.com/docs/firestore/query-data/index-overview)

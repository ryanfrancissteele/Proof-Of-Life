const express = require('express');
const { cert, initializeApp } = require('firebase-admin/app');
const { getFirestore } = require('firebase-admin/firestore');
const { getMessaging } = require('firebase-admin/messaging');

const serviceAccount = JSON.parse(process.env.FIREBASE_SERVICE_ACCOUNT_JSON);
initializeApp({ credential: cert(serviceAccount) });

const db = getFirestore();
const app = express();

app.get('/', (_req, res) => res.send('push server running'));

function buildMessage(data, token) {
  const { type, fromName, groupName, postCaption } = data;
  let title, body;

  switch (type) {
    case 'new_post':
      title = groupName ?? 'New post';
      body = postCaption
        ? `${fromName}: ${postCaption}`
        : `${fromName} posted in ${groupName}`;
      break;
    case 'member_joined':
      title = groupName ?? 'New member';
      body = `${fromName} joined ${groupName}`;
      break;
    case 'member_left':
      title = groupName ?? 'Member left';
      body = `${fromName} left ${groupName}`;
      break;
    case 'leadership_transfer':
      title = groupName ?? 'Leadership transfer';
      body = `You are now the leader of ${groupName}`;
      break;
    default:
      title = groupName ?? 'Notification';
      body = `New activity in ${groupName}`;
  }

  return {
    token,
    notification: { title, body },
    apns: { payload: { aps: { sound: 'default' } } },
    android: { notification: { sound: 'default' } },
    data: { groupId: data.groupId ?? '', type: type ?? '' },
  };
}

async function processPending() {
  const snap = await db
    .collection('notifications')
    .where('pushed', '==', false)
    .limit(50)
    .get();

  if (snap.empty) return;

  await Promise.all(
    snap.docs.map(async (doc) => {
      const data = doc.data();
      const toUserId = data.toUserId;
      if (!toUserId) {
        await doc.ref.update({ pushed: true });
        return;
      }

      const userSnap = await db.collection('users').doc(toUserId).get();
      const token = userSnap.data()?.fcmToken;

      if (!token) {
        await doc.ref.update({ pushed: true });
        return;
      }

      try {
        await getMessaging().send(buildMessage(data, token));
      } catch (err) {
        if (
          err.code === 'messaging/registration-token-not-registered' ||
          err.code === 'messaging/invalid-registration-token'
        ) {
          await db.collection('users').doc(toUserId).update({ fcmToken: null });
        }
      } finally {
        await doc.ref.update({ pushed: true });
      }
    })
  );
}

// Poll every 15 seconds
processPending();
setInterval(processPending, 15000);

const PORT = process.env.PORT || 3000;
app.listen(PORT, () => console.log(`Push server listening on ${PORT}`));

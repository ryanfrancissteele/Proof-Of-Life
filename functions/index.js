const { initializeApp } = require('firebase-admin/app');
const { getFirestore } = require('firebase-admin/firestore');
const { getMessaging } = require('firebase-admin/messaging');
const { onDocumentCreated } = require('firebase-functions/v2/firestore');

initializeApp();

function buildMessage(data, token) {
  const { type, fromName, groupName, postCaption } = data;

  let title = '';
  let body = '';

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
    apns: {
      payload: {
        aps: { sound: 'default' },
      },
    },
    android: {
      notification: { sound: 'default' },
    },
    data: {
      groupId: data.groupId ?? '',
      type: type ?? '',
    },
  };
}

exports.sendPushOnNotification = onDocumentCreated(
  'notifications/{docId}',
  async (event) => {
    const data = event.data?.data();
    if (!data) return;

    const toUserId = data.toUserId;
    if (!toUserId) return;

    const userSnap = await getFirestore()
      .collection('users')
      .doc(toUserId)
      .get();

    const token = userSnap.data()?.fcmToken;
    if (!token) return;

    const message = buildMessage(data, token);

    try {
      await getMessaging().send(message);
    } catch (err) {
      // Token may be stale — remove it so we don't retry endlessly
      if (
        err.code === 'messaging/registration-token-not-registered' ||
        err.code === 'messaging/invalid-registration-token'
      ) {
        await getFirestore()
          .collection('users')
          .doc(toUserId)
          .update({ fcmToken: null });
      }
    }
  }
);

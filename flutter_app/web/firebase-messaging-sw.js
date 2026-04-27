importScripts('https://www.gstatic.com/firebasejs/10.13.2/firebase-app-compat.js');
importScripts('https://www.gstatic.com/firebasejs/10.13.2/firebase-messaging-compat.js');

firebase.initializeApp({
  apiKey: 'AIzaSyBQf7z3xcNUTq-fOw42nHqGjp5xAdsHA0M',
  appId: '1:1045519295793:web:fe3b30f398b34eac86fc10',
  messagingSenderId: '1045519295793',
  projectId: 'proofoflife-f12ec',
  authDomain: 'proofoflife-f12ec.firebaseapp.com',
  storageBucket: 'proofoflife-f12ec.firebasestorage.app',
  measurementId: 'G-W7B0RBVCZR',
});

const messaging = firebase.messaging();

messaging.onBackgroundMessage((payload) => {
  const notification = payload.notification || {};
  const title = notification.title || 'Proof of Life';
  const options = {
    body: notification.body || '',
    icon: '/icons/Icon-192.png',
  };
  self.registration.showNotification(title, options);
});

# Proof of Life
### Created by: Daniela Schneider (uqf3cg), Ryan Steele (ykc3hp), Sita Suri (uft3xh), Edith Kao (ngf5nf)
*On our honor, we pledge that we have neither given nor received aid on this assignment.*

  Proof of Life is a private, group based social app intentionally designed for intimate circles of families and close friends. Within these groups, members can easily share “proof of life” moments (a picture + description) that capture the small but authentic everyday experiences that often go unshared on other content-publication platforms. A reverse-chronological group feed keeps these updates organized and easy to revisit, helping users stay connected  even over long periods of time. 

  To encourage consistent engagement, group members receive daily reminders that gently prompt them to share their updates as well as notifications when other group members leave, join, or post. Posts themselves are also designed to be low effort: users simply snap or upload a photo from their day, add a caption, and hit share. Users can submit their daily posts at any time, helping families sustain a sense of presence even when they are not all online simultaneously. Response features like reactions and in-thread comments make it easy to acknowledge each other without the time commitment of a phone call or the stress of chasing social media metrics. Group streaks are maintained and incremented each consecutive day that all members of a group submit a post, deepening a shared sense of presence and accountability within the group.

  The app is centered on reliability and trust, meaning authentication and authorization play a large role. Users can sign up with Google or an email-password combination, maintain a persistent session, manage profile details, and delete accounts cleanly. Group owners can create groups, invite members, and block or remove access from specific users, while group privacy rules ensure that only accepted members can see feed content or upload media. All images and files are securely stored in Amazon S3, and all information is protected in a Firestore database. 


### Local Running Instructions
To run, first `cd` into the `flutter_app` directory.

__Running on Android Studio Emulator:__

1. Open Android Studio and go to **Tools → Device Manager**
2. Click the play icon next to an existing virtual device, or click **Create Device** to set one up
3. Wait for the emulator to fully boot to the home screen
4. In your terminal (inside `flutter_app`), run:

```bash
flutter run
```

It will detect the running emulator automatically. To see all available devices, run `flutter devices`. To target a specific device, run `flutter run -d emulator-5554` (replace with your emulator ID).

__Running in Chrome (web - RECCOMENDED):__

Run `flutter run -d chrome`, then open DevTools, press `Ctrl+Shift+M`, and select a mobile device to see the layout.

__To run using S3 image uploads, note this may need to be adapted depending on OS and terminal type:__

```powershell
flutter run -d chrome `
  '--dart-define=AWS_ACCESS_KEY_ID=YOUR_ACCESS_KEY_HERE' `
  '--dart-define=AWS_SECRET_ACCESS_KEY=YOUR_SECRET_HERE' `
  '--dart-define=AWS_S3_BUCKET_NAME=direct-pol-upload-s3-bucket' `
  '--dart-define=AWS_S3_REGION=us-east-2'
```

__If you want to use AI generated prompts:__

Set up a key here: [https://aistudio.google.com/api-keys](https://aistudio.google.com/api-keys)

```bash
flutter run -d chrome --dart-define=GEMINI_API_KEY="your key here"
```

__To use both S3 and AI:__

```powershell
flutter run -d chrome `
  '--dart-define=AWS_ACCESS_KEY_ID=YOUR_ACCESS_KEY_HERE' `
  '--dart-define=AWS_SECRET_ACCESS_KEY=YOUR_SECRET_HERE' `
  '--dart-define=AWS_S3_BUCKET_NAME=direct-pol-upload-s3-bucket' `
  '--dart-define=AWS_S3_REGION=us-east-2' `
```
### Sources

Cursor Agent, Perplexity AI, Gemini


### Usage Instructions 

Login (google + email/password) or signup, notifications (clear, use to jump to feed, mute notifications), manage groups (create, join, leave, ban members, kick members, invite members via code, transfer ownership), post (delete posts, create posts with image + captions according to prompts, reply to post, like posts), feed (view feed, jump to specific date using calendar), edit profile (profile picture, first name, last name, delete profile, logout, view personal feed of all posts you have ever made), streaks (personal streak, group streak)


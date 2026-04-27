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

__Running in Chrome (web):__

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


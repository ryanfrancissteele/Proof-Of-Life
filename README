To run, run from `flutter_app` directory (`cd` into it). Either use Android Studio (start emulator, then run `flutter run` in terminal) or run `flutter run -d chrome`, then open DevTools, press `Ctrl+Shift+M`, and select a mobile device to see the layout. To see all emulator options, use `flutter run`.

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
  '--dart-define=GEMINI_API_KEY=YOUR_GEMINI_API_KEY'
```

To run, run from flutter_app directory (cd into it). either use android studio (start emulator then 'flutter run' in terminal) OR 
 'flutter run -d chrome' and then open dev tools (inspect), Ctrl+shift+M and select mobile device to see the layout. to see all emulator options, just use 'flutter run'

__To run using s3 image uploads, note this may need to be adapted depending on OS and terminal type:__

flutter run -d chrome `
  '--dart-define=AWS_ACCESS_KEY_ID=YOUR_ACCESS_KEY_HERE' `
  '--dart-define=AWS_SECRET_ACCESS_KEY=YOUR_SECRET_HERE' `
  '--dart-define=AWS_S3_BUCKET_NAME=direct-pol-upload-s3-bucket' `
  '--dart-define=AWS_S3_REGION=us-east-2'

 __If you want to use AI generated prompts:__
Set up a key here: [https://aistudio.google.com/api-keys](https://aistudio.google.com/api-keys) 

flutter run -d chrome --dart-define=GEMINI_API_KEY="your key here"
 
__To use both S3 and AI:__

flutter run -d chrome `
  '--dart-define=AWS_ACCESS_KEY_ID=YOUR_ACCESS_KEY_HERE' `
  '--dart-define=AWS_SECRET_ACCESS_KEY=YOUR_SECRET_HERE' `
  '--dart-define=AWS_S3_BUCKET_NAME=direct-pol-upload-s3-bucket' `
  '--dart-define=AWS_S3_REGION=us-east-2' `
  '--dart-define=GEMINI_API_KEY=YOUR_GEMINI_API_KEY'

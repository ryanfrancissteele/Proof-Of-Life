import 'dart:typed_data';

import 'package:aws_s3_upload_lite/aws_s3_upload_lite.dart';
import 'package:aws_s3_upload_lite/enum/acl.dart';

class S3StorageService {
  S3StorageService._();

  static final String _accessKey = const String.fromEnvironment('AWS_ACCESS_KEY_ID');
  static final String _secretKey = const String.fromEnvironment('AWS_SECRET_ACCESS_KEY');
  static final String _bucket = const String.fromEnvironment('AWS_S3_BUCKET_NAME');
  static final String _region = const String.fromEnvironment(
    'AWS_S3_REGION',
    defaultValue: 'us-east-2',
  );

  static bool get isConfigured =>
      _accessKey.isNotEmpty &&
      _secretKey.isNotEmpty &&
      _bucket.isNotEmpty &&
      _region.isNotEmpty;

  static Future<String> uploadBytes({
    required Uint8List bytes,
    required String key,
    String contentType = 'image/jpeg',
  }) async {
    if (!isConfigured) {
      throw StateError(
        'S3 is not configured. Set AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY, AWS_S3_BUCKET_NAME, and AWS_S3_REGION.',
      );
    }

    final normalizedKey = key
        .trim()
        .replaceAll('\\', '/')
        .replaceFirst(RegExp(r'^/+'), '');
    if (normalizedKey.isEmpty || normalizedKey.endsWith('/')) {
      throw ArgumentError.value(
        key,
        'key',
        'S3 object key must include a filename.',
      );
    }

    final uploadedUrl = await AwsS3.upload(
      accessKey: _accessKey,
      secretKey: _secretKey,
      file: bytes,
      bucket: _bucket,
      region: _region,
      destDir: '',
      filename: 'unused',
      key: normalizedKey,
      acl: ACL.bucket_owner_full_control,
      contentType: contentType,
    );

    final uploadedUri = Uri.tryParse(uploadedUrl);
    if (uploadedUri == null ||
        uploadedUri.path.isEmpty ||
        uploadedUri.path == '/') {
      throw StateError('S3 returned an invalid URL: $uploadedUrl');
    }

    return uploadedUrl;
  }
}

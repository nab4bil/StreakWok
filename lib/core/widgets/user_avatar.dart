import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';

/// Displays a user avatar from a compressed base64 data URI, a network URL,
/// or falls back cleanly to centered initials text.
class UserAvatar extends StatelessWidget {
  const UserAvatar({
    super.key,
    required this.fallbackText,
    this.photoSource,
    this.size = 38,
    this.borderRadius,
    this.backgroundColor = const Color(0xFF00D09E),
    this.foregroundColor = Colors.white,
    this.fontSize = 13,
  });

  final String fallbackText;
  final String? photoSource;
  final double size;
  final double? borderRadius;
  final Color backgroundColor;
  final Color foregroundColor;
  final double fontSize;

  static final Map<int, Uint8List> _decodedCache = {};

  static String? detectImageMimeType(Uint8List bytes) {
    // JPEG: FF D8 FF
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return 'image/jpeg';
    }
    // PNG: 89 50 4E 47 0D 0A 1A 0A
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47 &&
        bytes[4] == 0x0D &&
        bytes[5] == 0x0A &&
        bytes[6] == 0x1A &&
        bytes[7] == 0x0A) {
      return 'image/png';
    }
    // WebP: "RIFF"...."WEBP"
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return 'image/webp';
    }
    // GIF: "GIF8"
    if (bytes.length >= 6 &&
        bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x38) {
      return 'image/gif';
    }
    return null;
  }

  /// Verifies real binary image magic bytes (rejects renamed non-image files).
  static bool isSupportedImageBytes(Uint8List bytes) =>
      detectImageMimeType(bytes) != null;

  /// Encodes compressed image bytes into a compact data URI stored in Firestore.
  static String encodeDataUri(Uint8List bytes) {
    final mime = detectImageMimeType(bytes) ?? 'image/jpeg';
    return 'data:$mime;base64,${base64Encode(bytes)}';
  }

  /// Decodes a `data:image/...;base64,...` or raw base64 string into bytes.
  static Uint8List? decodePhotoBytes(String? source) {
    final trimmed = source?.trim() ?? '';
    if (trimmed.isEmpty ||
        trimmed.startsWith('http://') ||
        trimmed.startsWith('https://')) {
      return null;
    }
    final cacheKey = trimmed.hashCode;
    final cached = _decodedCache[cacheKey];
    if (cached != null) return cached;

    try {
      final commaIdx = trimmed.indexOf('base64,');
      final payload = commaIdx >= 0 ? trimmed.substring(commaIdx + 7) : trimmed;
      final bytes = base64Decode(payload);
      if (bytes.isEmpty || !isSupportedImageBytes(bytes)) return null;
      if (_decodedCache.length > 40) {
        _decodedCache.clear();
      }
      _decodedCache[cacheKey] = bytes;
      return bytes;
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final radius = borderRadius ?? (size / 2);
    final trimmed = photoSource?.trim();
    Widget? imageChild;

    if (trimmed != null && trimmed.isNotEmpty) {
      final memoryBytes = decodePhotoBytes(trimmed);
      if (memoryBytes != null) {
        imageChild = Image.memory(
          memoryBytes,
          width: size,
          height: size,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          errorBuilder: (_, __, ___) => _buildInitials(),
        );
      } else if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
        imageChild = Image.network(
          trimmed,
          width: size,
          height: size,
          fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => _buildInitials(),
        );
      }
    }

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(radius),
      ),
      clipBehavior: Clip.antiAlias,
      child: imageChild ?? _buildInitials(),
    );
  }

  Widget _buildInitials() {
    return Center(
      child: Text(
        fallbackText.isNotEmpty ? fallbackText : 'U',
        style: TextStyle(
          fontSize: fontSize,
          fontWeight: FontWeight.w800,
          color: foregroundColor,
        ),
      ),
    );
  }
}

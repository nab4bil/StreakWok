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

  /// Encodes compressed image bytes into a compact data URI stored in Firestore.
  static String encodeDataUri(Uint8List bytes) {
    return 'data:image/jpeg;base64,${base64Encode(bytes)}';
  }

  /// Decodes a `data:image/...;base64,...` or raw base64 string into bytes.
  static Uint8List? decodePhotoBytes(String? source) {
    final trimmed = source?.trim() ?? '';
    if (trimmed.isEmpty || trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return null;
    }
    final cacheKey = trimmed.hashCode;
    final cached = _decodedCache[cacheKey];
    if (cached != null) return cached;

    try {
      final commaIdx = trimmed.indexOf('base64,');
      final payload = commaIdx >= 0 ? trimmed.substring(commaIdx + 7) : trimmed;
      final bytes = base64Decode(payload);
      if (bytes.isEmpty) return null;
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

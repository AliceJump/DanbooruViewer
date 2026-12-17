class Post {
  final int id;
  final String rating;
  final String tagString;
  final String? fileUrl;
  final String? largeFileUrl;
  final String? previewFileUrl;
  final String? tagStringGeneral;
  final String? tagStringArtist;
  final String? tagStringCharacter;
  final String? tagStringCopyright;
  final String? tagStringMeta;
  final String? source;
  final int? imageWidth;
  final int? imageHeight;

  /// A sharper grid thumbnail when the site offers one. Session-only: it is
  /// not written by [toJson], so stored collections keep their schema.
  final String? thumbnailUrl;

  Post({
    required this.id,
    required this.rating,
    required this.tagString,
    this.fileUrl,
    this.largeFileUrl,
    this.previewFileUrl,
    this.tagStringGeneral,
    this.tagStringArtist,
    this.tagStringCharacter,
    this.tagStringCopyright,
    this.tagStringMeta,
    this.source,
    this.imageWidth,
    this.imageHeight,
    this.thumbnailUrl,
  });

  static String? _variantUrl(Object? mediaAsset, String type) {
    if (mediaAsset is! Map) return null;
    final variants = mediaAsset['variants'];
    if (variants is! List) return null;
    for (final variant in variants) {
      if (variant is Map && variant['type'] == type) {
        final url = variant['url'];
        return url is String && url.isNotEmpty ? url : null;
      }
    }
    return null;
  }

  factory Post.fromJson(Map<String, dynamic> json) {
    return Post(
      id: json['id'],
      thumbnailUrl: _variantUrl(json['media_asset'], '360x360'),
      // Older local records can contain only an ID. Keep them accessible
      // without inventing a rating or discarding the user's collection.
      rating: json['rating'] as String? ?? '',
      tagString: json['tag_string'] as String? ?? '',
      fileUrl: json['file_url'],
      largeFileUrl: json['large_file_url'],
      previewFileUrl: json['preview_file_url'],
      tagStringGeneral: json['tag_string_general'],
      tagStringArtist: json['tag_string_artist'],
      tagStringCharacter: json['tag_string_character'],
      tagStringCopyright: json['tag_string_copyright'],
      tagStringMeta: json['tag_string_meta'],
      source: json['source'],
      imageWidth: json['image_width'],
      imageHeight: json['image_height'],
    );
  }

  /// Parses a Moebooru (`yande.re/post.json`) post record into the shared model.
  factory Post.fromYandereJson(Map<String, dynamic> json) {
    final fileUrl = json['file_url'] as String?;
    final sampleUrl =
        (json['sample_url'] as String?) ?? (json['jpeg_url'] as String?);
    final previewUrl = json['preview_url'] as String?;
    return Post(
      id: json['id'] as int,
      rating: json['rating'] as String? ?? '',
      tagString: json['tags'] as String? ?? '',
      fileUrl: fileUrl ?? sampleUrl,
      largeFileUrl: sampleUrl ?? fileUrl,
      previewFileUrl: previewUrl ?? sampleUrl,
      source: json['source'] as String?,
      imageWidth: (json['width'] as num?)?.toInt(),
      imageHeight: (json['height'] as num?)?.toInt(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'rating': rating,
      'tag_string': tagString,
      'file_url': fileUrl,
      'large_file_url': largeFileUrl,
      'preview_file_url': previewFileUrl,
      'tag_string_general': tagStringGeneral,
      'tag_string_artist': tagStringArtist,
      'tag_string_character': tagStringCharacter,
      'tag_string_copyright': tagStringCopyright,
      'tag_string_meta': tagStringMeta,
      'source': source,
      'image_width': imageWidth,
      'image_height': imageHeight,
    };
  }
}

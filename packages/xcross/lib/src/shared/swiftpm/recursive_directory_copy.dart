// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:ffi';
import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:ffi/ffi.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

@internal
final class RecursiveDirectoryCopier {
  const RecursiveDirectoryCopier({
    required this.fileSystem,
    required this.paths,
  });

  final HostFileSystemInterface fileSystem;
  final p.Context paths;

  /// [canonicalNames] restores the spelling of known lowercased entries while
  /// copying, without case-only renames on a case-insensitive file system.
  Future<void> copy(
    String source,
    String destination, {
    Iterable<String> canonicalNames = const [],
  }) async {
    final pendingLinks = <(String, String)>[];
    final namesByLowercase = {
      for (final name in canonicalNames) name.toLowerCase(): name,
    };
    await _copyRegularEntries(
      source,
      destination,
      pendingLinks,
      namesByLowercase,
    );
    await _createPendingLinks(pendingLinks);
  }

  Future<void> _copyRegularEntries(
    String source,
    String destination,
    List<(String, String)> pendingLinks,
    Map<String, String> namesByLowercase,
  ) async {
    _requireRegularDestination(destination);
    await fileSystem.directory(destination).create(recursive: true);
    final outputNames = namesByLowercase.isEmpty ? null : <String>{};
    await for (final entity
        in fileSystem.directory(source).list(followLinks: false)) {
      final sourceName = paths.basename(entity.path);
      final outputName = namesByLowercase[sourceName] ?? sourceName;
      if (outputNames != null && !outputNames.add(outputName)) {
        throw FileSystemException('Conflicting names for $outputName', source);
      }
      final destPath = paths.join(destination, outputName);
      if (entity is Directory) {
        await _copyRegularEntries(
          entity.path,
          destPath,
          pendingLinks,
          namesByLowercase,
        );
      } else if (entity is File) {
        _requireRegularDestination(destPath);
        final destinationPath = fileSystem.file(destPath).path;
        await fileSystem.file(entity.path).copy(destinationPath);
        _clearReadOnlyAttributeOnWindows(destinationPath);
      } else if (entity is Link) {
        pendingLinks.add((
          destPath,
          await fileSystem.link(entity.path).target(),
        ));
      }
    }
  }

  void _requireRegularDestination(String path) {
    if (fileSystem.link(path).existsSync()) {
      throw FileSystemException(
        'Cannot copy regular entries over a symbolic link',
        path,
      );
    }
  }

  Future<void> _createPendingLinks(List<(String, String)> pendingLinks) async {
    while (pendingLinks.isNotEmpty) {
      var created = false;
      for (var index = pendingLinks.length - 1; index >= 0; index--) {
        final (path, target) = pendingLinks[index];
        if (!_linkTargetExists(path, target)) continue;
        await _replaceLink(path, target);
        pendingLinks.removeAt(index);
        created = true;
      }
      if (created) continue;
      for (final (path, target) in pendingLinks) {
        await _replaceLink(path, target);
      }
      break;
    }
  }

  bool _linkTargetExists(String linkPath, String target) {
    final resolvedTarget = paths.isAbsolute(target)
        ? target
        : paths.normalize(paths.join(paths.dirname(linkPath), target));
    return fileSystem.file(resolvedTarget).existsSync() ||
        fileSystem.directory(resolvedTarget).existsSync();
  }

  Future<void> _replaceLink(String path, String target) async {
    final link = fileSystem.link(path);
    if (link.existsSync()) {
      await link.delete();
    }
    await link.create(target);
  }

  // Windows' `CopyFileW`, which backs `File.copy`, carries the source file's
  // read-only attribute onto the copy. Build outputs must stay writable:
  // xcross post-processes them in place (llvm-strip on Release frameworks,
  // ad-hoc signature refreshes), and vendored binaries unpacked from archives
  // that keep their executable mode (0555) land read-only. Xcode's copy leaves
  // such products writable, so mirror that on Windows.
  void _clearReadOnlyAttributeOnWindows(String path) {
    if (paths.style != p.Style.windows) return;
    final nativePath = p.windows.normalize(path).toNativeUtf16();
    try {
      final attributes = _getFileAttributes(nativePath);
      if (attributes == _invalidFileAttributes ||
          attributes & _fileAttributeReadOnly == 0) {
        return;
      }
      if (_setFileAttributes(nativePath, attributes & ~_fileAttributeReadOnly) ==
          0) {
        throw FileSystemException('Could not clear read-only attribute', path);
      }
    } finally {
      malloc.free(nativePath);
    }
  }
}

const int _invalidFileAttributes = 0xffffffff;
const int _fileAttributeReadOnly = 0x1;

final int Function(Pointer<Utf16>) _getFileAttributes = DynamicLibrary.open(
  'kernel32.dll',
).lookupFunction<Uint32 Function(Pointer<Utf16>), int Function(Pointer<Utf16>)>(
  'GetFileAttributesW',
);
final int Function(Pointer<Utf16>, int) _setFileAttributes = DynamicLibrary.open(
  'kernel32.dll',
).lookupFunction<
  Int32 Function(Pointer<Utf16>, Uint32),
  int Function(Pointer<Utf16>, int)
>('SetFileAttributesW');

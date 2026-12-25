# SPFKFileSystem

[![Version](https://img.shields.io/github/v/tag/ryanfrancesconi/spfk-filesystem)](https://github.com/ryanfrancesconi/spfk-filesystem/tags)
[![Swift](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Fryanfrancesconi%2Fspfk-filesystem%2Fbadge%3Ftype%3Dswift-versions)](https://swiftpackageindex.com/ryanfrancesconi/spfk-filesystem)
[![Platforms](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Fryanfrancesconi%2Fspfk-filesystem%2Fbadge%3Ftype%3Dplatforms)](https://swiftpackageindex.com/ryanfrancesconi/spfk-filesystem)

File system utilities for working with files in place: enumerating directories, observing files
and volumes, Finder tags and extended attributes, and Finder-style file commands.

## Features

- Enumerate directory trees
- Observe known files for outside changes (`FileModificationObserver`)
- Shard a cache of many files across subdirectories by key prefix (`ShardedDirectory`)
- Observe volumes mounting, unmounting and being renamed
- Tell a content change from an attribute-only change (`FileModificationState`)
- Read and write Finder tags and extended attributes
- Detect a file whose content does not match its extension (`ContainerSignature`)
- Report why a file refuses a write (`FileLockState`)
- Rename, duplicate, move to trash and restore (`FileCommands`)
- Find the sidecars, edit records and Live Photo movies that move with a file (`FileCompanions`)
- Keep a copy of a file as it was before its first rendered save, linked to the file by an
  extended attribute (`OriginalsStore`)
- Finder tags, volume and modification observation, and the file commands are macOS only

## Concurrency

Swift 6 language mode with strict concurrency checking. `FileModificationObserver` is an actor
whose delegate is `Sendable` with an `async` method, so events arrive off the main actor. It
delivers batches one at a time and in order, each waiting for the previous delegate call to return;
only `stop()` cancels a delegate call, and it waits for that call to return. Events that arrive
while `suppress()` is held are discarded, not replayed when it ends. `VolumeObserver` is `@MainActor`.
`FileCommands` is `@MainActor` because `NSWorkspace` delivers duplicate and trash completions on the
calling queue. Its plan-based move and copy are synchronous and nonisolated, for a background task:
they check cancellation between groups and, when rolling back, undo what had finished.

## Notes

- Writing an extended attribute, including a Finder tag, changes a file's attribute modification
  date and not its content modification date. Compare the content date to decide whether to re-read
  a file.

## About

[Spongefork](https://spongefork.com) is a small software studio in Portland, Oregon. Founded in [1999](https://spongefork.com/history/) by musician and developer [Ryan Francesconi](https://ryanfrancesconi.com/), Spongefork began as a live audio improvisation instrument of the same name. From 2026, it returns as a home for media tools and experiments for anyone curating collections of sound, photos or video. Alongside the apps, Spongefork shares open source components on [GitHub](https://github.com/ryanfrancesconi).

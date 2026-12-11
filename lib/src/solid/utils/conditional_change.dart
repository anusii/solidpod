/// Change a file several devices may change, without losing their changes.
///
///
/// Copyright (C) 2026, Software Innovation Institute, ANU.
///
/// Licensed under the MIT License (the "License").
///
/// License: https://choosealicense.com/licenses/mit/.
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in
// all copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.
///
/// Authors: Graham Williams

library;

/// What [changeIfUnchanged] read and wrote: the [state] the file now holds
/// and its entity tag, [etag], or null when that is not known.

typedef TaggedState<S> = ({S state, String? etag});

/// What became of an attempt to write a file only if it was unchanged: either
/// it was refused because the file had changed in the meantime, or it was
/// written and is now at version [etag], where the server says.

typedef ConditionalWrite = ({bool conflict, String? etag});

/// Make a change to a file that other devices may be changing too, without
/// writing over what they have done.
///
/// The change is [apply]ed to [current], this device's copy, and that copy
/// is written back with [write] only if the file is still the version it was
/// read as, its entity tag. Should another device have changed the file in
/// the meantime, [write] reports a conflict and nothing is written; the file
/// is then [read] afresh, the change [apply]ed to that copy, and written
/// again, up to [maxAttempts] times.
///
/// With no copy, or no entity tag to make the write conditional on, as when
/// the server did not give one, the file is [read] first. [apply] changes
/// the state it is given and says whether it changed anything; when it did
/// not, nothing is written. It must make the same change whichever copy it
/// is given, as adding or removing an entry does.
///
/// Returns the state now on the server and its entity tag. Throws when the
/// file kept changing for [maxAttempts] attempts.

Future<TaggedState<S>> changeIfUnchanged<S>({
  required TaggedState<S>? current,
  required Future<TaggedState<S>> Function() read,
  required bool Function(S state) apply,
  required Future<ConditionalWrite> Function(S state, String? ifMatch) write,
  int maxAttempts = 5,
  void Function(int attempt)? onConflict,
}) async {
  var copy = current;
  for (var attempt = 1; ; attempt++) {
    if (copy == null || copy.etag == null) copy = await read();
    if (!apply(copy.state)) return copy;

    final result = await write(copy.state, copy.etag);
    if (!result.conflict) return (state: copy.state, etag: result.etag);

    onConflict?.call(attempt);
    if (attempt >= maxAttempts) {
      throw Exception(
        'The file kept changing while it was being updated; '
        'please try again.',
      );
    }
    copy = null;
  }
}

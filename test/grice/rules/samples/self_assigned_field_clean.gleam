//// Record updates self-assigned-field leaves alone, and the edits its
//// hints suggest. These functions never run.

import gleam/option.{None}
import gleam/uri.{type Uri}

pub type Cursor {
  Cursor(file: String, line: Int, column: Int)
}

/// A new value.
pub fn next_line(cursor: Cursor) -> Cursor {
  Cursor(..cursor, line: cursor.line + 1)
}

/// Another record's field.
pub fn same_line(cursor: Cursor, other: Cursor) -> Cursor {
  Cursor(..cursor, line: other.line)
}

/// Another field of the same record.
pub fn line_from_column(cursor: Cursor) -> Cursor {
  Cursor(..cursor, line: cursor.column)
}

/// A shorthand field, which names the variable `line`.
pub fn at_line(cursor: Cursor, line: Int) -> Cursor {
  Cursor(..cursor, line:)
}

/// A constructor of another module, whose fields this module can't count.
pub fn without_fragment(address: Uri) -> Uri {
  uri.Uri(..address, path: address.path, fragment: None)
}

/// The edit for `Cursor(..cursor, line: cursor.line)`, a copy, whose update
/// was all that fixed the parameter's type, so it's annotated.
pub fn copy(cursor: Cursor) -> Cursor {
  cursor
}

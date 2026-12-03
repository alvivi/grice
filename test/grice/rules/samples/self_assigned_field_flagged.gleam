//// Every form self-assigned-field reports, one per function where it can.
//// These functions never run: the module is here to be linted, and
//// compiled by every build with `--warnings-as-errors`, which shows the
//// compiler is silent on it.

pub type Cursor {
  Cursor(file: String, line: Int, column: Int)
}

pub type Editor {
  Editor(cursor: Cursor, title: String, dirty: Bool, path: String)
}

/// A field set to itself, beside one that changes.
pub fn next_line(cursor: Cursor) -> Cursor {
  Cursor(..cursor, line: cursor.line + 1, column: cursor.column)
}

/// The only field given, set to itself, which makes a copy.
pub fn copy(cursor: Cursor) -> Cursor {
  Cursor(..cursor, line: cursor.line)
}

/// A chain of field accesses.
pub fn first_line(editor: Editor) -> Cursor {
  Cursor(..editor.cursor, file: editor.cursor.file, line: 1)
}

/// Two fields set to themselves, a finding each.
pub fn rename(editor: Editor, title: String) -> Editor {
  Editor(..editor, cursor: editor.cursor, title:, dirty: editor.dirty)
}

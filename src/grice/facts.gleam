//// What a rule may ask about the module it's looking at.
////
//// Every rule hook gets the `ModuleFacts` of the module being linted. They
//// describe the module as it's compiled for the project's target: a
//// definition whose `@target` attribute names the other target isn't
//// there, whatever its kind, and neither is an import marked that way.
//// They also say which of the project's modules and types are internal,
//// and whether the module is linted.
////
//// The `kind` parameter says which facts a rule can ask for. Every rule
//// gets `Syntax` facts: the module's name, path, source, comments and
//// syntax tree, the project's target, which of the project's modules
//// and types are internal, and whether the module is linted. A rule built
//// with `rule.typed`
//// gets `Typed` facts, which also answer what girard, the type inference
//// grice uses, found: the type of an expression, what a name or field
//// access resolved to, and the type of a top-level definition. A typed
//// query never guesses: when girard has no answer, it says why with an
//// `Unknown`.
////
//// Spans count what glance counts on the target grice runs on: bytes on
//// Erlang and UTF-16 code units on JavaScript. The syntax tree, the
//// comments and the type queries all count the same units, so a rule can
//// compare their spans and pass them to `rule.report` as they are; grice
//// turns them into the byte offsets of its diagnostics.

import girard
import glance
import gleam/bool
import gleam/dict
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/pair
import gleam/result
import gleam/set.{type Set}
import gleam/string
import grice/internal/comments
import grice/internal/config
import grice/internal/line_index.{type LineIndex}
import grice/internal/loader
import grice/internal/typing.{type ModuleTypes}

// Facts
//
// The facts every rule gets, whatever its kind.

/// The facts about one module. The phantom `kind` is the kind of facts a
/// rule was built for: `Syntax` or `Typed`.
pub opaque type ModuleFacts(kind) {
  ModuleFacts(
    module_name: String,
    path: String,
    source: LineIndex,
    module: glance.Module,
    imports: List(String),
    comments: List(Comment),
    target: Target,
    internal_modules: Set(String),
    internal_types: Set(#(String, String)),
    linted: Bool,
    // The module as parsed, with every target's definitions, only when its
    // view for the target leaves something out: otherwise it's `module`.
    every_target: Option(glance.Module),
    // The words of the project's foreign sources that name the module.
    foreign_mentions: Set(String),
    // Whether `[erlang]`'s `application_start_module` names the module.
    application_start: Bool,
    // The modules gleam_stdlib supplies to the project.
    stdlib_modules: Set(String),
    // What girard found for the module: `None` when no rule asked for
    // types, or girard returned nothing for the module.
    types: Option(ModuleTypes),
  )
}

/// The kind of facts every rule gets: what can be read from the syntax tree
/// alone.
pub type Syntax

/// The module's name, such as `app/router`.
pub fn module_name(facts: ModuleFacts(kind)) -> String {
  facts.module_name
}

/// The module's path relative to the project root, such as
/// `src/app/router.gleam`.
pub fn path(facts: ModuleFacts(kind)) -> String {
  facts.path
}

/// The module's source. Spans in the syntax tree are offsets into it, in
/// glance's units: bytes on Erlang and UTF-16 code units on JavaScript.
pub fn source(facts: ModuleFacts(kind)) -> String {
  line_index.source(facts.source)
}

/// The module's syntax tree, with only the definitions compiled for the
/// project's target. Each list of definitions is in source order.
pub fn module(facts: ModuleFacts(kind)) -> glance.Module {
  facts.module
}

/// The names of the modules this one imports for the project's target,
/// project and dependency modules alike, in source order.
pub fn imports(facts: ModuleFacts(kind)) -> List(String) {
  facts.imports
}

/// A target the Gleam compiler builds for.
pub type Target {
  Erlang
  JavaScript
}

/// The target the project is linted for: its `gleam.toml`'s `target`, or
/// Erlang when it sets none. The module's facts describe it as compiled for
/// that target. A project can still build its code for the other target,
/// with `gleam run --target` or as a dependency of a project that does.
pub fn target(facts: ModuleFacts(kind)) -> Target {
  facts.target
}

/// Whether `module` is one of the project's internal modules: a module of
/// the project, under `src/`, `test/` or `dev/`, whose name matches a
/// pattern of `internal_modules` in `gleam.toml`, or, when that key is
/// absent and `name` is set, `<name>/internal` or a module under it.
///
/// The answer follows grice's reading of `gleam.toml`, which the
/// configuration guide describes. It's exact for the project's own
/// modules, and false for a dependency's, since grice doesn't read a
/// dependency's `gleam.toml`.
pub fn is_internal_module(facts: ModuleFacts(kind), module: String) -> Bool {
  set.contains(facts.internal_modules, module)
}

/// Whether the module is in the lint set, so rules report on it. A rule
/// built with `rule.whole_project` is also given the project's other
/// modules, for which this is `False`, and its reports on them are dropped.
/// Every other rule sees only linted modules.
pub fn is_linted(facts: ModuleFacts(kind)) -> Bool {
  facts.linted
}

/// Whether grice knows the type `name` of the project's module `module` to
/// be internal: a public custom type of an internal module or marked
/// `@internal`, or a type alias that isn't public API (private, marked
/// `@internal` or in an internal module) whose definition, as written,
/// names an internal type. A public alias named in that definition counts
/// as a name, its written arguments included, and what it stands for
/// doesn't count.
///
/// The answer is positive: `True` means internal, and `False` means grice
/// doesn't know the type to be internal. It answers for the types of the
/// modules the lint set loads, so it's also `False` for a type of any other
/// module, neither linted nor imported by a linted module, even one a
/// `rule.whole_project` rule sees, of a module that doesn't parse, of a
/// dependency, and for a name that isn't a type. A module that matches an
/// `internal_modules` pattern doesn't make every type of it internal: an
/// alias there that names only public types isn't. Like
/// `is_internal_module`, it follows grice's reading of `gleam.toml`, and it
/// reads the module as compiled for the project's target.
pub fn is_internal_type(
  facts: ModuleFacts(kind),
  module module: String,
  name name: String,
) -> Bool {
  set.contains(facts.internal_types, #(module, name))
}

/// The facts of a loaded module of `project`, with what girard found for it
/// when a rule asked for types, or an error when it doesn't parse, which
/// the loader has already reported for a linted module. Its comments are
/// read here, so only modules that get facts are scanned for them.
/// `linted` says whether it's in the lint set.
@internal
pub fn new(
  module: loader.Module,
  project: loader.Project,
  types: Option(ModuleTypes),
  linted linted: Bool,
) -> Result(ModuleFacts(Syntax), Nil) {
  use syntax <- result.map(result.replace_error(module.parsed, Nil))
  let target = project.config.target
  let view = loader.for_target(syntax, target)
  let dropped = dropped_spans(syntax, view)
  let every_target = case dropped {
    [] -> None
    [_, ..] -> Some(loader.for_every_target(syntax))
  }
  ModuleFacts(
    module_name: module.name,
    path: module.path,
    source: module.source,
    module: view,
    imports: loader.imports(syntax, target),
    comments: read_comments(module.source, dropped),
    // The configuration can't use the public type, as this module imports
    // it.
    target: case target {
      config.Erlang -> Erlang
      config.JavaScript -> JavaScript
    },
    internal_modules: project.internal_modules,
    internal_types: project.internal_types,
    linted:,
    every_target:,
    foreign_mentions: case project.scope {
      loader.WholeProject(foreign_mentions:, ..) ->
        dict.get(foreign_mentions, module.name) |> result.unwrap(set.new())
      loader.LintSet -> set.new()
    },
    // grice's TOML reader leaves a `\` escape as written, so with one in the
    // value, any module may be the one it names.
    application_start: case project.config.application_start_module {
      Some(start) ->
        string.contains(start, "\\")
        || loader.erlang_name(start) == loader.erlang_name(module.name)
      None -> False
    },
    stdlib_modules: project.stdlib_modules,
    types:,
  )
}

/// The module's syntax tree with the definitions of every target, imports
/// included, each list of definitions in source order: what the module
/// holds before `@target` attributes leave anything out.
@internal
pub fn module_for_every_target(facts: ModuleFacts(kind)) -> glance.Module {
  option.unwrap(facts.every_target, facts.module)
}

/// Whether `application_start_module` in the `[erlang]` table of
/// `gleam.toml` names the module, so the Erlang runtime calls its `start`
/// function when the application starts. The names are compared as the
/// compiler writes them in the application file, with each `/` turned into
/// `@`, so `my_app/application` and `my_app@application` both name the
/// module `my_app/application`. A value written with a `\` may name any
/// module, as far as grice can tell, so then every module may be it.
@internal
pub fn is_application_start_module(facts: ModuleFacts(kind)) -> Bool {
  facts.application_start
}

/// The words of the project's foreign sources that name the module, by its
/// Erlang module name or its JavaScript file name, that are names of the
/// project's functions, as `loader.foreign_mentions` reads them. Empty when
/// no rule of the run sees the whole project, since only then are foreign
/// sources read.
@internal
pub fn foreign_mentions(facts: ModuleFacts(kind)) -> Set(String) {
  facts.foreign_mentions
}

/// Whether gleam_stdlib supplies the module `module`, such as `gleam/int`,
/// to the project: the manifest's gleam_stdlib package comes from Hex,
/// whose releases can't change once published, and has the module, and no
/// other package and no module of the project has one of that name. A
/// rule that claims what a stdlib function returns asks it, beside what
/// girard resolved the call to. It's false for every module when the
/// project is gleam_stdlib itself, or its gleam_stdlib is a git or local
/// package.
@internal
pub fn is_stdlib_module(facts: ModuleFacts(Typed), module: String) -> Bool {
  set.contains(facts.stdlib_modules, module)
}

/// The index of the module's source, which report spans are checked
/// against.
@internal
pub fn line_index(facts: ModuleFacts(kind)) -> LineIndex {
  facts.source
}

/// The same facts, seen as another kind. Rule builders use it to hand a
/// rule the facts it was built for.
@internal
pub fn change_kind(facts: ModuleFacts(a)) -> ModuleFacts(b) {
  ModuleFacts(..facts, types: facts.types)
}

/// The same facts without what girard found, as if no rule had asked for
/// types: for a rule not built with `rule.typed`, which can't ask.
@internal
pub fn drop_types(facts: ModuleFacts(kind)) -> ModuleFacts(kind) {
  ModuleFacts(..facts, types: None)
}

/// The name and span of each top-level function, constant, custom type and
/// type alias of `module`: every definition but its imports.
@internal
pub fn definitions(module: glance.Module) -> List(#(String, glance.Span)) {
  list.flatten([
    list.map(module.functions, fn(function) {
      #(function.definition.name, function.definition.location)
    }),
    list.map(module.constants, fn(constant) {
      #(constant.definition.name, constant.definition.location)
    }),
    list.map(module.custom_types, fn(custom_type) {
      #(custom_type.definition.name, custom_type.definition.location)
    }),
    list.map(module.type_aliases, fn(alias) {
      #(alias.definition.name, alias.definition.location)
    }),
  ])
}

// Comments
//
// glance keeps no comments, so they're found by `grice/internal/comments`,
// which reads them as glexer, the lexer glance uses, does: a `//` inside a
// string isn't one. A comment inside a definition left out for the other
// target is left out with it, as rules never see that code.

/// A comment in the module's source.
pub type Comment {
  Comment(
    kind: CommentKind,
    /// The comment's span in the source, in glance's units: its `//`,
    /// `///` or `////`, and the rest of its line, without the line ending.
    span: glance.Span,
    /// What follows the `//`, `///` or `////`, such as `" TODO"` for
    /// `// TODO`.
    text: String,
  )
}

/// What a comment's first slashes make it.
pub type CommentKind {
  /// A regular comment, `//`.
  Regular
  /// A documentation comment for the definition below it, `///`.
  Doc
  /// A documentation comment for the module, `////`.
  ModuleDoc
}

/// The module's comments as it's compiled for the project's target, in
/// source order: a comment inside a definition whose `@target` attribute
/// names the other target isn't there.
pub fn comments(facts: ModuleFacts(kind)) -> List(Comment) {
  facts.comments
}

// The comments of `source`, except those inside the spans of `dropped`,
// the definitions the module's target view leaves out.
fn read_comments(
  source: LineIndex,
  dropped: List(glance.Span),
) -> List(Comment) {
  // What glance counts on this target. For a source that's all ASCII on
  // JavaScript, that's the same numbers as bytes, which take an encoding
  // to count there.
  let units = line_index.tree_units()
  use comments.Found(kind:, start:, marker:, text:) <- list.filter_map(
    comments.scan(line_index.source(source), units),
  )
  use <- bool.guard(
    when: list.any(dropped, fn(span) { span.start <= start && start < span.end }),
    return: Error(Nil),
  )
  // The scan gives an offset in glance's units and the text after the
  // marker, without the `\r` of a CRLF line ending, so the end is counted
  // in those units too.
  let end = start + marker + line_index.length(text, in: units)
  let kind = case kind {
    comments.Regular -> Regular
    comments.Doc -> Doc
    comments.ModuleDoc -> ModuleDoc
  }
  Ok(Comment(kind:, span: glance.Span(start, end), text:))
}

// The span of each top-level definition of `module`, imports included,
// that `view`, its target view, leaves out.
fn dropped_spans(
  module: glance.Module,
  view: glance.Module,
) -> List(glance.Span) {
  let kept = set.from_list(definition_spans(view))
  list.filter(definition_spans(module), fn(span) { !set.contains(kept, span) })
}

// The span of every top-level definition of a module, imports included.
fn definition_spans(module: glance.Module) -> List(glance.Span) {
  list.map(module.imports, fn(import_) { import_.definition.location })
  |> list.append(list.map(definitions(module), pair.second))
}

// Types
//
// What girard found, asked by span or by name. Spans match exactly, as
// glance gives them in the syntax tree of `module`. A query that girard
// can't answer says why, and the reasons are tried in a fixed order:
// whether girard returned anything for the module, whether it could use
// every module it needed, and then, on a miss, whether the span or name
// belongs to a definition girard couldn't type, or to one left out for the
// other target.

/// The kind of facts a rule built with `rule.typed` gets: the syntax facts,
/// and what girard found.
pub type Typed

/// Why a typed query has no answer. A rule that gets one stays silent
/// about what it asked, since grice never guesses what types can tell.
pub type Unknown {
  /// girard keeps nothing for this span or name: the span isn't one of an
  /// expression, a field access or a name in call position, or the name
  /// isn't a top-level function or constant of the module.
  NotRecorded
  /// The span lies inside, or the name is, the top-level definition
  /// `definition`, which girard couldn't type. grice reports each one as a
  /// `grice/untyped-definition` note.
  Skipped(definition: String)
  /// The span lies inside, or the name is, the top-level definition
  /// `definition`, which isn't compiled for the project's target.
  Dropped(definition: String)
  /// girard returned nothing for the module.
  NotInferred
  /// girard couldn't use these modules, which the module imports directly
  /// or reaches through other modules. girard types code that uses them as
  /// if they existed, and its answers can't be told apart from real ones,
  /// so no query on the module has an answer, whatever it asks.
  Unavailable(modules: List(String))
}

/// The type of the expression at `span`, the `location` glance gives it.
pub fn type_of(
  facts: ModuleFacts(Typed),
  span: glance.Span,
) -> Result(girard.Type, Unknown) {
  use types <- answer(facts)
  dict.get(types.expressions, span)
  |> result.map_error(fn(_) { why_missing(types, holds_span(span)) })
}

/// What the reference at `span` resolved to: a field access, with the
/// `location` glance gives it, or a name in call position (the callee of a
/// call, a capture or a `use`, or a function after a pipe), with the span
/// of that name.
pub fn resolution_of(
  facts: ModuleFacts(Typed),
  span: glance.Span,
) -> Result(girard.Resolution, Unknown) {
  use types <- answer(facts)
  dict.get(types.resolutions, span)
  |> result.map_error(fn(_) { why_missing(types, holds_span(span)) })
}

/// The type of the module's top-level function or constant `name`, with
/// its generic variables.
pub fn signature(
  facts: ModuleFacts(Typed),
  name: String,
) -> Result(girard.Scheme, Unknown) {
  use types <- answer(facts)
  dict.get(types.schemes, name)
  |> result.map_error(fn(_) {
    why_missing(types, fn(definition, _span) { definition == name })
  })
}

// Call `query` with what girard found for the module, unless girard
// returned nothing for it or couldn't use a module it needed.
fn answer(
  facts: ModuleFacts(kind),
  query: fn(ModuleTypes) -> Result(a, Unknown),
) -> Result(a, Unknown) {
  case facts.types {
    None -> Error(NotInferred)
    Some(typing.ModuleTypes(unavailable: [], ..) as types) -> query(types)
    Some(typing.ModuleTypes(unavailable:, ..)) ->
      Error(Unavailable(list.map(unavailable, fn(entry) { entry.module })))
  }
}

// Why girard keeps nothing for a query, given whether the top-level
// definition with a name and a span holds what it asks for. It's only
// worked out on a miss.
fn why_missing(
  types: ModuleTypes,
  holds: fn(String, glance.Span) -> Bool,
) -> Unknown {
  let skipped =
    list.find(types.skipped, fn(skipped) { holds(skipped.name, skipped.span) })
    |> result.map(fn(skipped) { Skipped(skipped.name) })
  use <- result.lazy_unwrap(skipped)
  list.find(types.dropped, fn(dropped) { holds(dropped.name, dropped.span) })
  |> result.map(fn(dropped) { Dropped(dropped.name) })
  |> result.unwrap(NotRecorded)
}

// Whether a definition's span holds the whole of `span`.
fn holds_span(span: glance.Span) -> fn(String, glance.Span) -> Bool {
  fn(_definition, outer: glance.Span) {
    outer.start <= span.start && span.end <= outer.end
  }
}

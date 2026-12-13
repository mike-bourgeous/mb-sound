# Says when the tree's Ruby sources changed while a spec run went on (an
# edit in the worktree during its own suite).  Code loaded before the edit
# then disagrees with what is read from disk during the run: method_source
# reads a doc comment by the loaded method's line number, so a help spec
# found `surface` undocumented when lines were added above it mid-run
# (spec/lib/mb/sound/help_spec.rb:982 on 2026-12-13; reproduced by inserting
# lines above a method before its comment was first read).  rake
# spec:parallel fails such a run and lists the files (ParallelSpecs#run);
# plain rspec prints them after the suite (spec_helper).
module SourceWatch
  ROOT = File.expand_path('../..', __dir__)

  # The Ruby files whose text a run reads: lib/, bin/, spec/, and the gems
  # vendored under gems/.
  GLOBS = %w[lib/**/*.rb bin/**/*.rb spec/**/*.rb gems/*/lib/**/*.rb].freeze

  module_function

  # { path => mtime } of the watched files under +root+.
  def snapshot(root = ROOT)
    GLOBS.flat_map { |g| Dir[File.join(root, g)] }.to_h { |f| [f, File.mtime(f)] }
  rescue SystemCallError
    {}
  end

  # Paths (relative to +root+) changed, added, or removed since +before+
  # (a #snapshot).
  def changed(before, after = snapshot, root = ROOT)
    (before.keys | after.keys).reject { |f| before[f] == after[f] }.sort.map { |f| f.delete_prefix("#{root}/") }
  end

  # Lines saying so, or [] when nothing changed.
  def message(files)
    return [] if files.empty?

    ["spec run: #{files.length} source file#{files.length == 1 ? '' : 's'} changed while it ran (an edit in this tree during the run): " \
     'what the specs read from disk (doc comments, line numbers) disagreed with the code they had loaded; run it again once the edits are done:',
     *files.first(10).map { |f| "  #{f}" }, *(files.length > 10 ? ["  and #{files.length - 10} more"] : [])]
  end
end

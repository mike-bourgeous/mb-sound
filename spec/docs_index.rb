# The design notes index: design/notes/README.md is generated from the
# summary block each note owns, so the architecture summary can't drift from
# the notes.
#
#   <!-- summary -->
#   3-5 lines: what the subsystem is, its entry points, the rules that bind
#   its users.
#   <!-- /summary -->
#
# `rake docs:index` writes it; spec/docs_index_spec.rb fails while it is
# stale, while a note lacks a summary or a group, while a term of
# spec/docs/architecture_terms.txt appears nowhere, and skips (a visible
# warning, not a failure) while CLAUDE.md is over BUDGET.  Loaded by the
# Rakefile and the spec, without mb-sound.
module DocsIndex
  ROOT = File.expand_path('..', __dir__)
  NOTES_DIR = File.join(ROOT, 'design/notes')
  INDEX_PATH = File.join(NOTES_DIR, 'README.md')
  CLAUDE_PATH = File.join(ROOT, 'CLAUDE.md')
  RULES_GLOB = File.join(ROOT, '.claude/rules/*.md')
  TERMS_PATH = File.join(ROOT, 'spec/docs/architecture_terms.txt')

  # CLAUDE.md's size budget in bytes.  It loads into every session, so it
  # holds the mission, how to think, and pointers; facts go in the notes and
  # rules in .claude/rules/ (loaded by path), hooks, or guard messages.
  BUDGET = 10_000

  SUMMARY = /^<!-- summary -->\n(.*?)\n<!-- \/summary -->$/m
  SUMMARY_MAX = 900
  SUMMARY_LINES = 1..6

  # Every note starts, right after its summary block, with a "## Quick
  # reference" of a few bullets naming the commands and APIs a reader needs
  # first (maintainer, 2026-10-31: "Every note gets one"; cleanup-2).
  QUICK_HEADING = '## Quick reference'
  QUICK = /<!-- \/summary -->\n\n## Quick reference\n\n((?:- [^\n]*\n)+)(?:\n|\z)/
  QUICK_BULLETS = 1..6
  QUICK_MAX = 1800

  # Paths a Quick reference names in backticks (checked to exist)
  QUICK_PATH = %r{\A(?:bin|spec|lib|ext|golden|gems|presets)/[\w./-]+\z}

  # Topic groups in reading order, each note with a short label (the index
  # uses the note's own title); every note is in exactly one
  GROUPS = {
    'Signal graph' => {
      'graph_nodes' => 'GraphNode DSL', 'graph_io' => 'Graph I/O: recipes, Ruby export, documents', 'library' => 'Library', 'importers' => 'Importers: finding foreign files', 'metadata' => 'Source metadata',
      'plan_layer' => 'Plan layer', 'feedback_loops' => 'Feedback loops', 'c_extensions' => 'C extensions', 'kernels' => 'Kernel registry', 'sound_guards' => 'Sound guards',
    },
    'Values, time, and channels' => {
      'numbers_lengths_phases' => 'Numbers, lengths, intervals, phases', 'params' => 'Params', 'arg_types' => 'Type-dispatched parameters',
      'curves' => 'Tweening curves', 'tempo_sync' => 'Tempo sync', 'multichannel' => 'Multichannel',
    },
    'Sound' => {
      'oscillators' => 'Oscillators and antialiasing', 'envelopes' => 'Envelopes', 'filters' => 'Filters', 'filter_bank' => 'Filter banks', 'delays' => 'Delays',
      'chorus' => 'Chorus', 'phaser' => 'Phaser', 'modulation' => 'Modulation effects', 'pitch_shift' => 'Pitch shifting', 'reverbs' => 'Reverbs', 'dynamics' => 'Dynamics', 'drums' => 'Drum machines', 'sampler' => 'Sampler',
      'textures' => 'Textures', 'granular' => 'Granular and spectral stretch', 'loops' => 'Loop files and tempo-following loops',
      'regions' => 'Timeline regions', 'signal_events' => 'Signal events',
      'sq80' => 'SQ-80 voice',
    },
    'Notes and structure' => {
      'sequences' => 'Sequences', 'generative' => 'Generative music', 'midi' => 'MIDI', 'structure' => 'Structure analysis',
      'analysis' => 'Sound-matching analysis', 'bar_stats' => 'Bar statistics', 'hand_tune' => 'Hand-tuning a fitted sound', 'trackers' => 'Tracker modules',
    },
    'Session and set' => {
      'arrangement' => 'Arrangement and Session groundwork', 'master_effects' => 'Master effects', 'buses' => 'Buses and sends',
      'cue' => 'CUE and MAIN', 'racks' => 'Racks and typed ports', 'genres' => 'Genre templates',
    },
    'Console, UI, and scripts' => {
      'method_modules' => 'Method modules', 'help' => 'Console help', 'help_tutorial' => 'Help tutorial (design)', 'plotting' => 'Plotting', 'drawing' => 'Drawing: graphs, racks, lanes',
      'terminal_ui' => 'Terminal UI', 'stage' => 'Stage: large letters and pictures', 'sound_design_ui' => 'Sound-design screen', 'control_surface' => 'Control surfaces', 'scripts' => 'Scripts',
      'release' => 'Releases and installing',
    },
    'Audio I/O' => { 'audio_io' => 'Audio I/O', 'latency_probe' => 'Latency probe' },
    'Testing' => { 'testing' => 'Testing: tiers, merge trains, fuzzers' },
  }.freeze

  module_function

  # Note basenames (without .md) on disk, the index left out
  def notes
    Dir[File.join(NOTES_DIR, '*.md')].map { |f| File.basename(f, '.md') }.reject { |n| n == 'README' }.sort
  end

  def note_text(name)
    File.read(File.join(NOTES_DIR, "#{name}.md"))
  end

  def title(name)
    note_text(name)[/\A# (.+)$/, 1] or raise "design/notes/#{name}.md has no '# Title' first line"
  end

  def summary(name)
    note_text(name)[SUMMARY, 1]&.strip
  end

  # Problems with the notes and GROUPS, as messages (empty when fine)
  def note_problems
    grouped = GROUPS.values.flat_map(&:keys)
    problems = []
    (grouped.tally.select { |_, n| n > 1 }.keys).each { |n| problems << "#{n} is in more than one GROUPS entry" }
    (grouped - notes).each { |n| problems << "GROUPS names #{n}, which has no design/notes/#{n}.md" }
    (notes - grouped).each { |n| problems << "design/notes/#{n}.md is in no DocsIndex::GROUPS entry (spec/docs_index.rb)" }
    notes.each do |n|
      s = summary(n)
      next problems << "design/notes/#{n}.md has no <!-- summary --> ... <!-- /summary --> block" if s.nil?

      problems << "design/notes/#{n}.md's summary is #{s.bytesize} bytes (at most #{SUMMARY_MAX})" if s.bytesize > SUMMARY_MAX
      unless SUMMARY_LINES.cover?(s.lines.length)
        problems << "design/notes/#{n}.md's summary has #{s.lines.length} lines (#{SUMMARY_LINES.min}-#{SUMMARY_LINES.max})"
      end
      problems << "design/notes/#{n}.md's summary has a heading" if s.match?(/^#/)
    end
    problems
  end

  # Problems with every note's Quick reference, as messages
  def quick_reference_problems
    notes.flat_map { |n| quick_problems_of("design/notes/#{n}.md", note_text(n)) }
  end

  # Problems with the Quick reference in +text+ (a note's Markdown, named
  # +label+ in the messages)
  def quick_problems_of(label, text)
    q = text[QUICK, 1]
    return ["#{label} has no '#{QUICK_HEADING}' of '- ' bullets right after its summary block"] if q.nil?

    problems = []
    bullets = q.lines.length
    problems << "#{label}'s Quick reference has #{bullets} bullets (#{QUICK_BULLETS.min}-#{QUICK_BULLETS.max})" unless QUICK_BULLETS.cover?(bullets)
    problems << "#{label}'s Quick reference is #{q.bytesize} bytes (at most #{QUICK_MAX})" if q.bytesize > QUICK_MAX
    count = text.scan(/^#{QUICK_HEADING}/).length
    problems << "#{label} has #{count} Quick reference headings" if count != 1
    q.scan(/`([^`]+)`/).flatten.grep(QUICK_PATH).each do |path|
      problems << "#{label}'s Quick reference names #{path}, which doesn't exist" unless File.exist?(File.join(ROOT, path))
    end
    problems
  end

  def index_text
    out = +<<~HEAD
      # Design notes

      <!-- Generated by `rake docs:index` from each note's summary block; edit the notes (and spec/docs_index.rb's GROUPS), not this file. -->

      One note per subsystem: what it is for, its current design with reasons and measurements, and the alternatives still open or deferred.  Notes describe today's answer, not a boundary, and can lag the code: check the code where your question lives.  Read the topic's note before changing a subsystem, and update the note (its summary block too, then `rake docs:index`) when its behavior changes.  Why something is the way it is: `git log -S'<phrase>' -- design/notes/`.
    HEAD
    GROUPS.each do |group, names|
      out << "\n## #{group}\n"
      names.each_key do |n|
        out << "\n### [#{title(n)}](#{n}.md)\n\n#{summary(n)}\n"
      end
    end
    out
  end

  def claude_text
    File.read(CLAUDE_PATH)
  end

  # The path-scoped rules (.claude/rules/*.md), joined
  def rules_text
    Dir[RULES_GLOB].sort.map { |f| File.read(f) }.join("\n")
  end

  # Messages for generated text that differs from what rake docs:index writes
  def stale_problems
    current = File.exist?(INDEX_PATH) ? File.read(INDEX_PATH) : nil
    current == index_text ? [] : ['design/notes/README.md is stale: run `rake docs:index`']
  end

  def write!
    raise note_problems.join("\n") unless note_problems.empty?

    File.write(INDEX_PATH, index_text)
  end

  # [[section, term], ...] from architecture_terms.txt
  def terms
    section = nil
    File.readlines(TERMS_PATH, chomp: true).filter_map do |l|
      next if l.empty? || l.start_with?('# ')
      if l.start_with?('## ')
        section = l[3..]
        next
      end

      [section, l]
    end
  end

  # Terms appearing in none of CLAUDE.md, the rules, the index, and the notes
  def missing_terms
    # A note's own path counts as present while the note exists (the index
    # links notes by relative name; CLAUDE.md no longer carries the map)
    paths = notes.map { |n| "design/notes/#{n}.md" }
    text = [claude_text, rules_text, (File.exist?(INDEX_PATH) ? File.read(INDEX_PATH) : ''), *paths, *notes.map { |n| note_text(n) }].join("\n")
    terms.reject { |_, t| text.include?(t) }
  end

  # design/notes/x.md references in CLAUDE.md naming notes that don't exist
  def dangling_references
    claude_text.scan(%r{design/notes/([\w-]+)\.md}).flatten.uniq.reject { |n| n == 'README' || notes.include?(n) }
  end

  # [[heading, bytes], ...] of CLAUDE.md's sections, biggest first
  def sections
    t = claude_text
    heads = t.enum_for(:scan, /^##+ .+$/).map { Regexp.last_match }
    heads.each_with_index.map { |m, i|
      stop = heads[i + 1]&.begin(0) || t.length
      [m[0], t[m.begin(0)...stop].bytesize]
    }.sort_by { |_, b| -b }
  end

  # [[path, bytes], ...] of the files CLAUDE.md imports with @path (outside
  # code spans and blocks); they load into every session with it but don't
  # count toward BUDGET (`rake docs:size` lists them)
  def imports
    t = claude_text.gsub(/^```.*?^```/m, '').gsub(/`[^`\n]*`/, '')
    t.scan(%r{(?<![\w@./])@([\w./-]+\.md)\b}).flatten.uniq.filter_map { |p|
      f = File.join(ROOT, p)
      [p, File.size(f)] if File.exist?(f)
    }
  end

  # nil within BUDGET, else a message naming the biggest sections
  def size_warning(budget: BUDGET)
    size = claude_text.bytesize
    return nil if size <= budget

    top = sections.first(5).map { |h, b| "#{h} #{(b / 1000.0).round(1)} KB" }
    "CLAUDE.md is #{(size / 1000.0).round(1)} KB, over its #{budget / 1000} KB budget (DocsIndex::BUDGET); " \
      "move architecture into design/notes/ (biggest sections: #{top.join('; ')})"
  end
end

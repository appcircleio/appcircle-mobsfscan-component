# ─── Coverage (must start before loading main.rb) ─────────────────────────────
unless defined?(Coverage) && Coverage.running?
  require 'coverage'
  Coverage.start
end

# ─── Dependencies ─────────────────────────────────────────────────────────────
require 'rspec'
require 'rspec/core/formatters/base_formatter'
require 'fileutils'
require 'json'
require 'open3'
require 'rbconfig'
require 'stringio'
require 'tmpdir'

MAIN_RB = File.expand_path('../main.rb', __dir__)
SAMPLE_PROJECTS = File.expand_path('sample_projects', __dir__)

# ─── Custom Formatter ─────────────────────────────────────────────────────────
class ReadableFormatter < RSpec::Core::Formatters::BaseFormatter
  RSpec::Core::Formatters.register(
    self,
    :example_group_started,
    :example_group_finished,
    :example_passed,
    :example_failed,
    :example_pending,
    :dump_summary
  )

  PASS  = "\e[32;1m[ PASS ]\e[0m"
  FAIL  = "\e[31;1m[ FAIL ]\e[0m"
  ERROR = "\e[31;1m[ERROR ]\e[0m"
  SKIP  = "\e[33;1m[ SKIP ]\e[0m"

  DIVIDER     = "\e[90m#{'─' * 72}\e[0m"
  DIVIDER_FAT = "\e[90m#{'═' * 72}\e[0m"

  GROUP_COLORS = [
    "\e[34;1m",
    "\e[35;1m",
    "\e[36;1m",
    "\e[33;1m",
  ].freeze

  def initialize(output)
    super
    @depth    = 0
    @top_idx  = -1
    @failures = []
    @counts   = { passed: 0, failed: 0, pending: 0 }
  end

  def example_group_started(notification)
    group = notification.group
    if group.parent_groups.size <= 1
      output.puts if @depth.zero?
      @top_idx = (@top_idx + 1) % GROUP_COLORS.size
      output.puts "  #{GROUP_COLORS[@top_idx]}#{group.description}\e[0m"
    else
      output.puts "    #{'  ' * (@depth - 1)}\e[90m▸ \e[0m\e[37m#{group.description}\e[0m"
    end
    @depth += 1
  end

  def example_group_finished(_notification)
    @depth -= 1 if @depth > 0
  end

  def example_passed(notification)
    @counts[:passed] += 1
    print_example(PASS, notification.example)
  end

  def example_failed(notification)
    @counts[:failed] += 1
    ex    = notification.example
    exc   = ex.execution_result.exception
    badge = exc.is_a?(RSpec::Expectations::ExpectationNotMetError) ? FAIL : ERROR
    print_example(badge, ex)
    @failures << notification
  end

  def example_pending(notification)
    @counts[:pending] += 1
    ex = notification.example
    output.puts "    #{'  ' * [0, @depth - 1].max}#{SKIP}  #{ex.description}"
  end

  def dump_summary(notification)
    output.puts
    output.puts DIVIDER_FAT

    unless @failures.empty?
      output.puts "\n  \e[1;31mFailures:\e[0m\n"
      @failures.each_with_index do |n, i|
        ex  = n.example
        exc = ex.execution_result.exception
        output.puts "  \e[1m#{i + 1}) #{ex.full_description}\e[0m"
        exc.message.lines.first(6).each { |line| output.puts "     \e[31m#{line.rstrip}\e[0m" }
        output.puts "     \e[90m# #{ex.location}\e[0m"
        output.puts
      end
      output.puts DIVIDER
    end

    t   = notification.examples.size
    p   = @counts[:passed]
    f   = @counts[:failed]
    s   = @counts[:pending]
    sec = format('%.3fs', notification.duration)

    parts = ["\e[32m#{p} passed\e[0m"]
    parts << "\e[31m#{f} failed\e[0m"  if f > 0
    parts << "\e[33m#{s} pending\e[0m" if s > 0

    overall = f.zero? ? "\e[32;1m✔  All #{t} tests passed\e[0m" : "\e[31;1m✖  #{f} of #{t} tests failed\e[0m"
    output.puts "\n  #{overall}"
    output.puts "  #{parts.join('  |  ')}  \e[90m(#{sec})\e[0m"
    output.puts DIVIDER_FAT
  end

  private

  def print_example(badge, example)
    indent = '  ' * [0, @depth - 1].max
    time   = format('%.3fs', example.execution_result.run_time)
    output.puts "    #{indent}#{badge}  #{example.description}  \e[90m(#{time})\e[0m"
  end
end

# ─── Load main.rb (top-level execution is guarded by __FILE__ == $PROGRAM_NAME)
require_relative '../main.rb'

# ─── Global State Helpers ─────────────────────────────────────────────────────
INPUT_KEYS = %w[
  AC_REPOSITORY_DIR AC_STEP_TEMP AC_TEMP_DIR AC_OUTPUT_DIR AC_ENV_FILE_PATH
  AC_MOBSFSCAN_SOURCE_PATH AC_MOBSFSCAN_SCAN_TYPE AC_MOBSFSCAN_VERSION
  AC_MOBSFSCAN_OUTPUT_FORMATS AC_MOBSFSCAN_SEVERITY_THRESHOLD AC_MOBSFSCAN_MIN_SCORE
  AC_MOBSFSCAN_CONFIG_PATH AC_MOBSFSCAN_SAVE_REPORT AC_MOBSFSCAN_TIMEOUT
  AC_MOBSFSCAN_EXTRA_PARAMETERS AC_MOBSFSCAN_SCAN_MODE AC_MOBSFSCAN_ADVANCE_TIMEOUT
  PIP_INDEX_URL PIP_NO_INDEX PIP_FIND_LINKS
  MOBSF_HOME AC_RUNNER_DIR
].freeze

def reset_inputs
  INPUT_KEYS.each { |key| ENV.delete(key) }
  $repository_path = nil
  $output_path = nil
  $env_file_path = nil
  $venv_path = nil
  $report_path = nil
  $source_path = nil
  $scan_type = nil
  $config_path = nil
  $extra_parameters = []
  ENV.delete('PIP_INDEX_URL')
  ENV.delete('PIP_EXTRA_INDEX_URL')
  $scan_mode = nil
  $step_temp = nil
  $minimum_score = nil
end

def capture_abort
  buffer = StringIO.new
  original = $stderr
  $stderr = buffer
  aborted = false
  begin
    yield
  rescue SystemExit
    aborted = true
  ensure
    $stderr = original
  end
  return aborted ? buffer.string : nil
end

def silence_stderr
  original = $stderr
  $stderr = StringIO.new
  yield
ensure
  $stderr = original
end

def capture_stdout
  buffer = StringIO.new
  original = $stdout
  $stdout = buffer
  begin
    yield
  ensure
    $stdout = original
  end
  return buffer.string
end

# ─── Report Helpers ───────────────────────────────────────────────────────────
def build_report(results, errors = [])
  return { 'errors' => errors, 'mobsfscan_version' => '1.0.0', 'results' => results }
end

def build_rule(severity, file_count)
  files = []
  file_count.times do |index|
    files.push({ 'file_path' => "/src/File#{index}.java", 'match_lines' => [index + 1, index + 1] })
  end
  return { 'files' => files, 'metadata' => { 'severity' => severity } }
end

# ─── Subprocess Helper ────────────────────────────────────────────────────────
def run_main(source, env = {}, fake_mobsf = nil)
  Dir.mktmpdir do |workspace|
    step_temp = File.join(workspace, 'step_temp')
    output_dir = File.join(workspace, 'output')
    env_file = File.join(workspace, 'env_file')
    FileUtils.mkdir_p([step_temp, output_dir])
    FileUtils.touch(env_file)

    mobsf_env = {}
    if fake_mobsf
      mobsf_env['MOBSF_HOME'] =
        plant_fake_mobsf(workspace, fake_mobsf[:report], fake_mobsf.fetch(:exit_code, 0))
    end

    clean_env = INPUT_KEYS.each_with_object({}) { |key, acc| acc[key] = nil }
                          .merge(
                            'AC_REPOSITORY_DIR' => SAMPLE_PROJECTS,
                            'AC_STEP_TEMP' => step_temp,
                            'AC_TEMP_DIR' => step_temp,
                            'AC_OUTPUT_DIR' => output_dir,
                            'AC_ENV_FILE_PATH' => env_file,
                            'AC_MOBSFSCAN_SOURCE_PATH' => source,
                            'AC_MOBSFSCAN_SEVERITY_THRESHOLD' => 'none',
                            'AC_MOBSFSCAN_OUTPUT_FORMATS' => 'sarif,json'
                          )
                          .merge(mobsf_env)
                          .merge(wheelhouse_input(env))
                          .merge(env)
                          .reject { |_, value| value.nil? }

    stdout_str, stderr_str, status = launch_main(clean_env, workspace)
    outputs = {}
    File.readlines(env_file, chomp: true).reject(&:empty?).each do |line|
      key, value = line.split('=', 2)
      outputs[key] = value
    end

    args_file = File.join(workspace, 'last-args')
    yield({
      stdout: stdout_str,
      stderr: stderr_str,
      success: status.success?,
      outputs: outputs,
      output_dir: output_dir,
      mobsf_args: File.file?(args_file) ? File.read(args_file).strip : nil,
      mobsf_zip: File.join(workspace, 'received.zip')
    })
  end
end

def wheelhouse_input(env)
  wheelhouse = ENV['MOBSFSCAN_WHEELHOUSE']
  return {} if wheelhouse.nil? || wheelhouse.empty?
  return {} if %w[AC_MOBSFSCAN_VERSION PIP_INDEX_URL
                  PIP_FIND_LINKS].any? { |key| env.key?(key) }

  return { 'PIP_NO_INDEX' => '1', 'PIP_FIND_LINKS' => wheelhouse }
end

def read_json_report(result, filename)
  return JSON.parse(File.read(File.join(result[:output_dir], filename)))
end

def e2e_enabled?
  return ENV['MOBSFSCAN_E2E'] == '1'
end

# ─── Subprocess Coverage ──────────────────────────────────────────────────────
# The ENV validation and end to end examples run main.rb in a child process, so
# the guarded top-level code only executes there. A small helper preloaded with
# `ruby -r` collects the child's line coverage of main.rb, and it is merged into
# the report printed at the end of the run.
COVERAGE_TMP = Dir.mktmpdir('mobsfscan_coverage')
at_exit { FileUtils.rm_rf(COVERAGE_TMP) }

CHILD_COVERAGE_HELPER = File.join(COVERAGE_TMP, 'child_coverage.rb')
File.write(CHILD_COVERAGE_HELPER, <<~'RUBY')
  require 'coverage'
  require 'json'
  Coverage.start

  at_exit do
    out = ENV['MOBSFSCAN_TEST_COVERAGE_OUT']
    if out && !out.empty?
      main = Coverage.result.select { |path, _| path.end_with?('/main.rb') }
      File.write(out, JSON.generate(main))
    end
  end
RUBY

$subprocess_coverage = nil

def merge_subprocess_coverage(path)
  return unless File.file?(path)

  JSON.parse(File.read(path)).each_value do |lines|
    $subprocess_coverage ||= Array.new(lines.size)
    lines.each_with_index do |count, i|
      next if count.nil?

      $subprocess_coverage[i] = $subprocess_coverage[i].to_i + count
    end
  end
end

# Runs main.rb the way the runner does. The absolute Ruby path keeps the launch
# independent of the child's PATH, which the PATH examples take away.
def launch_main(env, workspace)
  coverage_out = File.join(workspace, 'coverage.json')
  result = Open3.capture3(env.merge('MOBSFSCAN_TEST_COVERAGE_OUT' => coverage_out),
                          RbConfig.ruby, '-r', CHILD_COVERAGE_HELPER, MAIN_RB)
  merge_subprocess_coverage(coverage_out)
  return result
end

# ─── Fake Toolchain Helper ────────────────────────────────────────────────────
# A stand-in python3 for the ENV validation examples. It answers `-V` and
# `-m venv`, and the virtualenv it creates holds a pip that installs nothing and
# a mobsfscan that writes an empty report. The real toolchain never runs and
# nothing reaches the network.
def plant_fake_python(workspace)
  bin = File.join(workspace, 'fake_bin')
  FileUtils.mkdir_p(bin)
  python = File.join(bin, 'python3')
  File.write(python, <<~SH)
    #!/bin/sh
    if [ "$1" = "-V" ]; then
      echo "Python 3.12.1"
      exit 0
    fi
    if [ "$1" = "-m" ] && [ "$2" = "venv" ]; then
      /bin/mkdir -p "$3/bin"
      printf '#!/bin/sh\\necho "Successfully installed mobsfscan-1.0.0"\\nexit 0\\n' > "$3/bin/pip"
      cat > "$3/bin/mobsfscan" <<'EOF'
    #!/bin/sh
    if [ "$1" = "--version" ]; then
      echo "mobsfscan: v1.0.0"
      exit 0
    fi
    output=""
    while [ $# -gt 0 ]; do
      if [ "$1" = "-o" ]; then output="$2"; shift 2; else shift; fi
    done
    echo '{"errors": [], "mobsfscan_version": "1.0.0", "results": {}}' > "$output"
    exit 0
    EOF
      /bin/chmod 755 "$3/bin/pip" "$3/bin/mobsfscan"
      exit 0
    fi
    echo "unexpected python3 call: $*" >&2
    exit 1
  SH
  FileUtils.chmod(0o755, python)

  return bin
end

# Runs main.rb against the fake toolchain. Pass nil as a value to unset that
# variable in the child, so the ambient environment cannot leak into a
# missing-variable example.
def run_step(env = {})
  Dir.mktmpdir do |workspace|
    step_temp = File.join(workspace, 'step_temp')
    output_dir = File.join(workspace, 'output')
    env_file = File.join(workspace, 'env_file')
    FileUtils.mkdir_p([step_temp, output_dir])
    FileUtils.touch(env_file)
    fake_bin = plant_fake_python(workspace)

    clean_env = INPUT_KEYS.each_with_object({}) { |key, acc| acc[key] = nil }
                          .merge('PIP_EXTRA_INDEX_URL' => nil,
                                 'AC_REPOSITORY_DIR' => SAMPLE_PROJECTS,
                                 'AC_STEP_TEMP' => step_temp,
                                 'AC_OUTPUT_DIR' => output_dir,
                                 'AC_ENV_FILE_PATH' => env_file,
                                 'AC_MOBSFSCAN_SOURCE_PATH' => 'clean',
                                 'PATH' => [fake_bin, '/usr/bin', '/bin'].join(File::PATH_SEPARATOR))
                          .merge(env)

    stdout_str, stderr_str, status = launch_main(clean_env, workspace)
    outputs = {}
    File.readlines(env_file, chomp: true).reject(&:empty?).each do |line|
      key, value = line.split('=', 2)
      outputs[key] = value
    end

    yield({
      stdout: stdout_str,
      stderr: stderr_str,
      success: status.success?,
      outputs: outputs,
      output_dir: output_dir,
      workspace: workspace
    })
  end
end

# ─── Tests ────────────────────────────────────────────────────────────────────

# ─── 0. Loading main.rb as a library ──────────────────────────────────────────
RSpec.describe 'loading main.rb' do
  it 'does not run the step when required' do
    expect($step_temp).to be_nil
    expect(defined?($report) ? $report : nil).to be_nil
  end

  it 'exits 0 and prints nothing when required by another script' do
    stdout_str, stderr_str, status = Open3.capture3(
      { 'AC_STEP_TEMP' => nil, 'AC_TEMP_DIR' => nil, 'AC_REPOSITORY_DIR' => nil },
      RbConfig.ruby, '-e', "require #{MAIN_RB.inspect}; puts defined?(run_command)"
    )
    expect(status.success?).to be true
    expect(stdout_str.strip).to eq('method')
    expect(stderr_str).to be_empty
  end
end

# ─── 1. env_has_key & env_default ─────────────────────────────────────────────
RSpec.describe '#env_has_key' do
  before { reset_inputs }
  after { reset_inputs }

  context 'positive path – key present and non-empty' do
    it 'returns the value' do
      ENV['AC_MOBSFSCAN_VERSION'] = '1.0.0'
      expect(env_has_key('AC_MOBSFSCAN_VERSION')).to eq('1.0.0')
    end
  end

  context 'negative path – missing key' do
    it 'raises SystemExit naming the key' do
      message = capture_abort { env_has_key('AC_MOBSFSCAN_VERSION') }
      expect(message).to include('AC_MOBSFSCAN_VERSION')
    end
  end

  context 'negative path – empty string value' do
    it 'raises SystemExit' do
      ENV['AC_MOBSFSCAN_VERSION'] = ''
      expect { env_has_key('AC_MOBSFSCAN_VERSION') }.to raise_error(SystemExit)
    end
  end
end

RSpec.describe '#env_default' do
  before { reset_inputs }
  after { reset_inputs }

  context 'positive path' do
    it 'returns the value when the key is set' do
      ENV['AC_MOBSFSCAN_SCAN_TYPE'] = 'android'
      expect(env_default('AC_MOBSFSCAN_SCAN_TYPE', 'auto')).to eq('android')
    end

    it 'strips surrounding whitespace' do
      ENV['AC_MOBSFSCAN_SCAN_TYPE'] = '  ios  '
      expect(env_default('AC_MOBSFSCAN_SCAN_TYPE', 'auto')).to eq('ios')
    end
  end

  context 'negative path – unset or empty' do
    it 'returns the default when the key is unset' do
      expect(env_default('AC_MOBSFSCAN_SCAN_TYPE', 'auto')).to eq('auto')
    end

    it 'returns the default when the value is an empty string' do
      ENV['AC_MOBSFSCAN_SCAN_TYPE'] = ''
      expect(env_default('AC_MOBSFSCAN_SCAN_TYPE', 'auto')).to eq('auto')
    end

    it 'returns a nil default for an optional input' do
      expect(env_default('AC_MOBSFSCAN_CONFIG_PATH', nil)).to be_nil
    end
  end
end

RSpec.describe '#get_step_temp' do
  before { reset_inputs }
  after { reset_inputs }

  context 'positive path – running as a marketplace component' do
    it 'uses AC_STEP_TEMP as is' do
      ENV['AC_STEP_TEMP'] = '/tmp/step-temp'
      expect(get_step_temp).to eq('/tmp/step-temp')
    end
  end

  context 'positive path – running as a Custom Script' do
    it 'falls back to its own folder under AC_TEMP_DIR' do
      ENV['AC_TEMP_DIR'] = '/tmp/build-temp'
      expect(get_step_temp).to eq('/tmp/build-temp/appcircle_mobsfscan')
    end

    it 'prefers AC_STEP_TEMP when both are set' do
      ENV['AC_STEP_TEMP'] = '/tmp/step-temp'
      ENV['AC_TEMP_DIR'] = '/tmp/build-temp'
      expect(get_step_temp).to eq('/tmp/step-temp')
    end
  end

  context 'negative path – neither variable set' do
    it 'aborts naming both variables' do
      message = capture_abort { get_step_temp }
      expect(message).to include('AC_STEP_TEMP')
      expect(message).to include('AC_TEMP_DIR')
    end
  end
end

# ─── 2. abort_script ──────────────────────────────────────────────────────────
RSpec.describe '#abort_script' do
  context 'positive path' do
    it 'raises SystemExit' do
      expect { capture_abort { abort_script('fatal error') } }.not_to raise_error
      expect(capture_abort { abort_script('fatal error') }).not_to be_nil
    end

    it 'prefixes the message with the Appcircle error marker' do
      message = capture_abort { abort_script('fatal error') }
      expect(message).to include('@@[error] fatal error')
    end
  end

  context 'negative path – non-string argument' do
    it 'still raises SystemExit when given an exception object' do
      expect { abort_script(RuntimeError.new('err')) }.to raise_error(SystemExit)
    end
  end
end

# ─── 3. mask_secrets ──────────────────────────────────────────────────────────
RSpec.describe '#mask_secrets' do
  before { reset_inputs }
  after { reset_inputs }

  context 'positive path – no index URL configured' do
    it 'returns the text unchanged' do
      expect(mask_secrets('pip install mobsfscan==1.0.0')).to eq('pip install mobsfscan==1.0.0')
    end
  end

  context 'positive path – PIP_INDEX_URL configured' do
    it 'replaces the credentialed URL with a placeholder' do
      ENV['PIP_INDEX_URL'] = 'https://user:token@pypi.internal/simple'
      masked = mask_secrets("Looking in indexes: #{ENV['PIP_INDEX_URL']}")
      expect(masked).not_to include('token')
      expect(masked).to include('***')
    end

    it 'also scrubs PIP_EXTRA_INDEX_URL' do
      ENV['PIP_EXTRA_INDEX_URL'] = 'https://user:secret@extra.internal/simple'
      expect(mask_secrets("index #{ENV['PIP_EXTRA_INDEX_URL']}")).not_to include('secret')
    end
  end
end

# ─── 4. run_command ───────────────────────────────────────────────────────────
RSpec.describe '#run_command' do
  before { reset_inputs }
  after { reset_inputs }

  context 'positive path – command succeeds' do
    it 'returns stdout and a zero exit code' do
      stdout_str = nil
      exit_code = nil
      capture_stdout do
        stdout_str, _stderr_str, exit_code = run_command(%w[sh -c echo\ hello], true)
      end
      expect(stdout_str.strip).to eq('hello')
      expect(exit_code).to eq(0)
    end

    it 'logs the command with the Appcircle command marker' do
      log = capture_stdout { run_command(%w[sh -c true], true) }
      expect(log).to include('@@[command]')
    end
  end

  context 'negative path – command fails' do
    it 'returns the exit code and stderr when skip_abort is true' do
      stderr_str = nil
      exit_code = nil
      capture_stdout do
        _stdout_str, stderr_str, exit_code = run_command(['sh', '-c', 'echo boom >&2; exit 3'], true)
      end
      expect(exit_code).to eq(3)
      expect(stderr_str).to include('boom')
    end

    it 'raises SystemExit when skip_abort is false' do
      message = nil
      capture_stdout { message = capture_abort { run_command(%w[false], false) } }
      expect(message).not_to be_nil
    end
  end

  context 'negative path – executable missing' do
    it 'aborts with a readable message' do
      message = nil
      capture_stdout { message = capture_abort { run_command(%w[definitely-not-on-this-runner], true) } }
      expect(message).to include('was not found on this runner')
    end
  end

  context 'positive path – output larger than the pipe buffer' do
    it 'captures every line' do
      stdout_str = nil
      capture_stdout do
        stdout_str, = run_command(['sh', '-c', 'i=0; while [ $i -lt 20000 ]; do ' \
                                   'echo "line $i"; i=$((i+1)); done'], true, 60)
      end
      expect(stdout_str.lines.length).to eq(20_000)
      expect(stdout_str.lines.last.strip).to eq('line 19999')
    end
  end

  context 'negative path – timeout exceeded' do
    it 'terminates the command so a stuck scan cannot hang the build' do
      message = nil
      capture_stdout { message = capture_abort { run_command(%w[sleep 30], true, 1) } }
      expect(message).to include('exceeded the 1 second timeout')
    end

    it 'fires at the timeout rather than after the kill grace period' do
      elapsed = nil
      capture_stdout do
        capture_abort do
          started = monotonic_now()
          run_command(%w[sleep 30], true, 1)
        ensure
          elapsed = monotonic_now() - started
        end
      end
      expect(elapsed).to be < 2.5
    end

    it 'does not wait on a background process that outlived the command' do
      stdout_str = nil
      exit_code = nil
      elapsed = nil
      capture_stdout do
        started = monotonic_now()
        stdout_str, _stderr_str, exit_code = run_command(
          ['sh', '-c', 'sleep 30 & echo started'], true, 2)
        elapsed = monotonic_now() - started
      end
      expect(elapsed).to be < 5
      expect(stdout_str.strip).to eq('started')
      expect(exit_code).to eq(0)
    end

    it 'escalates to KILL when the command ignores TERM' do
      message = nil
      elapsed = nil
      capture_stdout do
        started = monotonic_now()
        message = capture_abort { run_command(['sh', '-c', 'trap "" TERM; sleep 30'], true, 1) }
        elapsed = monotonic_now() - started
      end
      expect(message).to include('exceeded the 1 second timeout')
      expect(elapsed).to be < 10
    end
  end
end

RSpec.describe '#run_command – arguments and errors' do
  before { reset_inputs }
  after { reset_inputs }

  context 'positive path' do
    it 'logs the command shell-escaped with the @@[command] tag' do
      log = capture_stdout { run_command(['echo', 'My Project'], true) }
      expect(log).to include('@@[command] echo My\\ Project')
    end

    it 'masks a configured index URL in the logged command' do
      ENV['PIP_INDEX_URL'] = 'https://user:token@pypi.internal/simple'
      log = capture_stdout { run_command(['echo', ENV['PIP_INDEX_URL']], true) }
      expect(log).not_to include('token')
      expect(log).to include('@@[command] echo ***')
    end

    it 'passes the environment and arguments as an array in a new process group' do
      allow(Open3).to receive(:popen3).and_call_original
      capture_stdout { run_command(['echo', 'a; rm -rf /'], true, nil, { 'VIRTUAL_ENV' => '/venv' }) }
      expect(Open3).to have_received(:popen3)
        .with({ 'VIRTUAL_ENV' => '/venv' }, 'echo', 'a; rm -rf /', pgroup: true)
    end

    it 'returns stderr of a successful command without aborting' do
      result = nil
      capture_stdout { result = run_command(['sh', '-c', 'echo note >&2'], false) }
      expect(result).to eq(['', "note\n", 0])
    end
  end

  context 'negative path' do
    it 'aborts with the masked stderr when skip_abort is false' do
      ENV['PIP_INDEX_URL'] = 'https://user:token@pypi.internal/simple'
      message = nil
      capture_stdout do
        message = capture_abort { run_command(['sh', '-c', "echo #{ENV['PIP_INDEX_URL']} >&2; exit 4"], false) }
      end
      expect(message).to eq("@@[error] ***\n")
    end

    it 'aborts when the process cannot be reaped and reports no exit code' do
      out_r, out_w = IO.pipe
      err_r, err_w = IO.pipe
      out_w.close
      err_w.close
      stdin = double('stdin', close: nil)
      wait_thr = double('wait_thr', pid: 999_999)
      allow(wait_thr).to receive(:join).with(nil).and_return(wait_thr)
      allow(wait_thr).to receive(:join).with(REAP_TIMEOUT).and_return(nil)
      allow(Open3).to receive(:popen3).and_return([stdin, out_r, err_r, wait_thr])

      message = nil
      capture_stdout { message = capture_abort { run_command(['/venv/bin/mobsfscan'], true) } }
      expect(message).to include('`mobsfscan` could not be terminated on this runner')
      expect(out_r).to be_closed
      expect(err_r).to be_closed
    end

    it 'raises on a nil command' do
      expect { capture_stdout { run_command(nil, true) } }.to raise_error(NoMethodError)
    end

    it 'raises on an empty command' do
      expect { capture_stdout { run_command([], true) } }.to raise_error(ArgumentError)
    end
  end
end

# ─── 4a. monotonic_now ────────────────────────────────────────────────────────
RSpec.describe '#monotonic_now' do
  it 'returns seconds as a Float' do
    expect(monotonic_now).to be_a(Float)
  end

  it 'never goes backwards and measures elapsed time' do
    first = monotonic_now
    sleep 0.05
    second = monotonic_now
    expect(second - first).to be >= 0.05
  end

  it 'reads the monotonic clock, not the wall clock' do
    allow(Time).to receive(:now).and_return(Time.at(0))
    expect(monotonic_now).to be > 0
  end
end

# ─── 4b. read_stream ──────────────────────────────────────────────────────────
RSpec.describe '#read_stream' do
  context 'positive path' do
    it 'returns a thread that appends every line to the buffer' do
      reader, writer = IO.pipe
      buffer = +''
      thread = read_stream(reader, buffer)
      expect(thread).to be_a(Thread)
      writer.write("one\ntwo\nlast without newline")
      writer.close
      thread.join(5)
      expect(buffer).to eq("one\ntwo\nlast without newline")
      reader.close
    end

    it 'leaves the buffer empty for a stream with no output' do
      reader, writer = IO.pipe
      writer.close
      buffer = +''
      read_stream(reader, buffer).join(5)
      expect(buffer).to eq('')
      reader.close
    end
  end

  context 'negative path' do
    it 'swallows IOError from a stream closed before reading' do
      reader, writer = IO.pipe
      reader.close
      writer.close
      thread = read_stream(reader, +'')
      expect { thread.join(5) }.not_to raise_error
      expect(thread.alive?).to be false
    end

    it 'swallows Errno::EBADF' do
      io = double('io')
      allow(io).to receive(:each_line).and_raise(Errno::EBADF)
      expect { read_stream(io, +'').join(5) }.not_to raise_error
    end

    it 'lets any other error surface when the thread is joined' do
      io = double('io')
      allow(io).to receive(:each_line).and_raise(RuntimeError, 'decode failure')
      previous = Thread.report_on_exception
      Thread.report_on_exception = false
      thread = read_stream(io, +'')
      expect { thread.join(5) }.to raise_error(RuntimeError, 'decode failure')
    ensure
      Thread.report_on_exception = previous
    end

    it 'fails in the thread on a nil stream' do
      previous = Thread.report_on_exception
      Thread.report_on_exception = false
      thread = read_stream(nil, +'')
      expect { thread.join(5) }.to raise_error(NoMethodError)
    ensure
      Thread.report_on_exception = previous
    end
  end
end

# ─── 4c. stop_readers ─────────────────────────────────────────────────────────
RSpec.describe '#stop_readers' do
  before do
    stub_const('READER_DRAIN_TIMEOUT', 0.2)
    stub_const('KILL_GRACE_TIMEOUT', 0.2)
  end

  context 'positive path' do
    it 'leaves the streams open when every reader has finished' do
      reader, writer = IO.pipe
      writer.close
      thread = read_stream(reader, +'')
      thread.join(5)
      stop_readers([thread], [reader])
      expect(reader).not_to be_closed
      reader.close
    end

    it 'handles an empty reader list' do
      expect { stop_readers([], []) }.not_to raise_error
    end
  end

  context 'negative path' do
    it 'closes the streams so a reader blocked on an inherited pipe is released' do
      reader, writer = IO.pipe
      thread = read_stream(reader, +'')
      started = monotonic_now
      stop_readers([thread], [reader])
      expect(monotonic_now - started).to be < 2
      expect(reader).to be_closed
      expect(thread.join(1)).not_to be_nil
      writer.close
    end

    it 'kills a reader that does not stop after its stream is closed' do
      stuck = Thread.new { sleep 30 }
      stream = StringIO.new
      stop_readers([stuck], [stream])
      stuck.join(1)
      expect(stuck.alive?).to be false
      expect(stream).to be_closed
    end

    it 'raises on nil readers' do
      expect { stop_readers(nil, []) }.to raise_error(NoMethodError)
    end
  end
end

# ─── 4d. kill_process_group ───────────────────────────────────────────────────
RSpec.describe '#kill_process_group' do
  before do
    stub_const('KILL_GRACE_TIMEOUT', 0.5)
    stub_const('KILL_POLL_INTERVAL', 0.05)
  end

  def spawn_group(*command)
    pid = Process.spawn(*command, pgroup: true, out: File::NULL, err: File::NULL)
    [pid, Process.detach(pid)]
  end

  context 'positive path' do
    it 'terminates the whole group with TERM' do
      pid, waiter = spawn_group('sleep', '30')
      kill_process_group(pid)
      expect(waiter.join(5).value.termsig).to eq(Signal.list['TERM'])
    end

    it 'stops after TERM once the group is gone' do
      sent = []
      allow(self).to receive(:signal_process_group) do |_pid, signal|
        sent << signal
        signal == 'TERM'
      end
      kill_process_group(4321)
      expect(sent).to eq(['TERM', 0])
    end
  end

  context 'negative path' do
    it 'escalates to KILL when the group ignores TERM' do
      pid, waiter = spawn_group('sh', '-c', 'trap "" TERM; sleep 30')
      sleep 0.2
      kill_process_group(pid)
      expect(waiter.join(5).value.termsig).to eq(Signal.list['KILL'])
    end

    it 'sends KILL only after the grace period' do
      sent = []
      allow(self).to receive(:signal_process_group) do |_pid, signal|
        sent << signal
        true
      end
      started = monotonic_now
      kill_process_group(4321)
      expect(monotonic_now - started).to be >= 0.5
      expect(sent.first).to eq('TERM')
      expect(sent.last).to eq('KILL')
      expect(sent.count('KILL')).to eq(1)
    end

    it 'does nothing more when the group is already gone' do
      sent = []
      allow(self).to receive(:signal_process_group) do |_pid, signal|
        sent << signal
        false
      end
      kill_process_group(4321)
      expect(sent).to eq(['TERM'])
    end

    it 'raises on a nil pid' do
      expect { kill_process_group(nil) }.to raise_error(NoMethodError)
    end
  end
end

# ─── 4e. signal_process_group ─────────────────────────────────────────────────
RSpec.describe '#signal_process_group' do
  context 'positive path' do
    it 'returns true for a live group' do
      pid = Process.spawn('sleep', '30', pgroup: true)
      waiter = Process.detach(pid)
      expect(signal_process_group(pid, 0)).to be true
      Process.kill('KILL', -pid)
      waiter.join(5)
    end

    it 'signals the group, not just the leader' do
      allow(Process).to receive(:kill).and_return(1)
      signal_process_group(1234, 'TERM')
      expect(Process).to have_received(:kill).with('TERM', -1234)
    end
  end

  context 'negative path' do
    it 'returns false when the group no longer exists' do
      pid = Process.spawn('true', pgroup: true)
      Process.wait(pid)
      expect(signal_process_group(pid, 0)).to be false
    end

    it 'returns false when the runner is not allowed to signal the group' do
      allow(Process).to receive(:kill).and_raise(Errno::EPERM)
      expect(signal_process_group(1234, 'TERM')).to be false
    end

    it 'raises on an unknown signal name' do
      pid = Process.spawn('sleep', '30', pgroup: true)
      waiter = Process.detach(pid)
      expect { signal_process_group(pid, 'NOPE') }.to raise_error(ArgumentError)
    ensure
      Process.kill('KILL', -pid)
      waiter.join(5)
    end
  end
end

# ─── 5. get_source_path ───────────────────────────────────────────────────────
RSpec.describe '#get_source_path' do
  before { reset_inputs }
  after { reset_inputs }

  context 'positive path' do
    it 'defaults to the repository directory' do
      Dir.mktmpdir do |repo|
        $repository_path = repo
        expect(get_source_path).to eq(File.expand_path(repo))
      end
    end

    it 'resolves a relative path against the repository directory' do
      Dir.mktmpdir do |repo|
        FileUtils.mkdir_p(File.join(repo, 'android/app'))
        $repository_path = repo
        ENV['AC_MOBSFSCAN_SOURCE_PATH'] = 'android/app'
        expect(get_source_path).to eq(File.expand_path(File.join(repo, 'android/app')))
      end
    end

    it 'uses an absolute path as is' do
      Dir.mktmpdir do |repo|
        Dir.mktmpdir do |other|
          $repository_path = repo
          ENV['AC_MOBSFSCAN_SOURCE_PATH'] = other
          expect(get_source_path).to eq(File.expand_path(other))
        end
      end
    end
  end

  context 'negative path – path does not exist' do
    it 'aborts with a readable message' do
      Dir.mktmpdir do |repo|
        $repository_path = repo
        ENV['AC_MOBSFSCAN_SOURCE_PATH'] = 'does/not/exist'
        expect(capture_abort { get_source_path }).to include('does not exist')
      end
    end
  end
end

# ─── 6. get_scan_type ─────────────────────────────────────────────────────────
RSpec.describe '#get_scan_type' do
  before { reset_inputs }
  after { reset_inputs }

  context 'positive path' do
    it 'defaults to auto' do
      expect(get_scan_type).to eq('auto')
    end

    it 'downcases an explicit override' do
      ENV['AC_MOBSFSCAN_SCAN_TYPE'] = 'iOS'
      expect(get_scan_type).to eq('ios')
    end
  end

  context 'negative path – unsupported value' do
    it 'aborts and names the supported values' do
      ENV['AC_MOBSFSCAN_SCAN_TYPE'] = 'windows'
      message = capture_abort { get_scan_type }
      expect(message).to include('windows')
      expect(message).to include('android')
    end
  end
end

# ─── 7. get_severity_threshold ────────────────────────────────────────────────
RSpec.describe '#get_severity_threshold' do
  before { reset_inputs }
  after { reset_inputs }

  context 'positive path' do
    it 'defaults to critical' do
      expect(get_severity_threshold).to eq('critical')
    end

    it 'accepts none for report only mode' do
      ENV['AC_MOBSFSCAN_SEVERITY_THRESHOLD'] = 'NONE'
      expect(get_severity_threshold).to eq('none')
    end
  end

  context 'negative path – unsupported value' do
    it 'aborts and names the supported values' do
      ENV['AC_MOBSFSCAN_SEVERITY_THRESHOLD'] = 'blocker'
      message = capture_abort { get_severity_threshold }
      expect(message).to include('blocker')
      expect(message).to include('critical, normal, low, none')
    end
  end
end

# ─── 8. get_output_formats ────────────────────────────────────────────────────
RSpec.describe '#get_output_formats' do
  before { reset_inputs }
  after { reset_inputs }

  context 'positive path' do
    it 'defaults to sarif, matching the step form default' do
      expect(get_output_formats).to eq(%w[sarif])
    end

    it 'still accepts a comma separated list' do
      ENV['AC_MOBSFSCAN_OUTPUT_FORMATS'] = 'sarif,json,html'
      expect(get_output_formats).to eq(%w[sarif json html])
    end

    it 'normalizes whitespace and removes duplicates' do
      ENV['AC_MOBSFSCAN_OUTPUT_FORMATS'] = ' JSON , sarif ,json'
      expect(get_output_formats).to eq(%w[json sarif])
    end
  end

  context 'negative path – unsupported format' do
    it 'aborts and names both the bad value and the supported ones' do
      ENV['AC_MOBSFSCAN_OUTPUT_FORMATS'] = 'json,pdf'
      message = capture_abort { get_output_formats }
      expect(message).to include('pdf')
      expect(message).to include('gitlab-sast')
    end
  end

  context 'negative path – nothing requested' do
    it 'aborts when the value holds only separators' do
      ENV['AC_MOBSFSCAN_OUTPUT_FORMATS'] = ' , '
      expect(capture_abort { get_output_formats }).to include('At least one output format')
    end
  end
end

# ─── 9. get_scan_timeout ──────────────────────────────────────────────────────
RSpec.describe '#get_scan_timeout' do
  before { reset_inputs }
  after { reset_inputs }

  context 'positive path' do
    it 'defaults to 900 seconds' do
      expect(get_scan_timeout).to eq(900)
    end

    it 'accepts an explicit value' do
      ENV['AC_MOBSFSCAN_TIMEOUT'] = '60'
      expect(get_scan_timeout).to eq(60)
    end
  end

  context 'negative path – not a positive number' do
    it 'aborts on zero' do
      ENV['AC_MOBSFSCAN_TIMEOUT'] = '0'
      expect { get_scan_timeout }.to raise_error(SystemExit)
    end

    it 'aborts on a non-numeric value' do
      ENV['AC_MOBSFSCAN_TIMEOUT'] = 'soon'
      expect { get_scan_timeout }.to raise_error(SystemExit)
    end

    it 'aborts on a value with a unit suffix instead of reading 15 seconds' do
      ENV['AC_MOBSFSCAN_TIMEOUT'] = '15m'
      expect { get_scan_timeout }.to raise_error(SystemExit)
    end

    it 'aborts on exponent notation instead of reading 1 second' do
      ENV['AC_MOBSFSCAN_TIMEOUT'] = '1e3'
      expect { get_scan_timeout }.to raise_error(SystemExit)
    end

    it 'aborts on a negative value and names it' do
      ENV['AC_MOBSFSCAN_TIMEOUT'] = '-30'
      expect(capture_abort { get_scan_timeout }).to include('Invalid timeout `-30`')
    end

    it 'falls back to the default when the input is empty' do
      ENV['AC_MOBSFSCAN_TIMEOUT'] = ''
      expect(get_scan_timeout).to eq(900)
    end
  end
end

# ─── 9a. get_enum_input ───────────────────────────────────────────────────────
RSpec.describe '#get_enum_input' do
  before { ENV.delete('MOBSFSCAN_TEST_KEY') }
  after { ENV.delete('MOBSFSCAN_TEST_KEY') }

  context 'positive path' do
    it 'returns an allowed value, trimmed and downcased' do
      ENV['MOBSFSCAN_TEST_KEY'] = '  Android '
      expect(get_enum_input('MOBSFSCAN_TEST_KEY', 'auto', SCAN_TYPES, 'scan type')).to eq('android')
    end

    it 'returns the default when the key is missing' do
      expect(get_enum_input('MOBSFSCAN_TEST_KEY', 'auto', SCAN_TYPES, 'scan type')).to eq('auto')
    end

    it 'returns the default when the value is empty' do
      ENV['MOBSFSCAN_TEST_KEY'] = ''
      expect(get_enum_input('MOBSFSCAN_TEST_KEY', 'auto', SCAN_TYPES, 'scan type')).to eq('auto')
    end
  end

  context 'negative path' do
    it 'aborts naming the label, the value and the allowed values' do
      ENV['MOBSFSCAN_TEST_KEY'] = 'Windows'
      message = capture_abort { get_enum_input('MOBSFSCAN_TEST_KEY', 'auto', SCAN_TYPES, 'scan type') }
      expect(message).to eq("@@[error] Invalid scan type `windows`. Supported values: auto, android, ios.\n")
    end

    it 'aborts on a whitespace-only value instead of using the default' do
      ENV['MOBSFSCAN_TEST_KEY'] = '   '
      expect { get_enum_input('MOBSFSCAN_TEST_KEY', 'auto', SCAN_TYPES, 'scan type') }
        .to raise_error(SystemExit)
    end

    it 'raises on a nil default when the key is missing' do
      expect { get_enum_input('MOBSFSCAN_TEST_KEY', nil, SCAN_TYPES, 'scan type') }
        .to raise_error(NoMethodError)
    end
  end
end

# ─── 9b. get_positive_number_input ────────────────────────────────────────────
RSpec.describe '#get_positive_number_input' do
  before { ENV.delete('MOBSFSCAN_TEST_KEY') }
  after { ENV.delete('MOBSFSCAN_TEST_KEY') }

  context 'positive path' do
    it 'returns the value as an Integer' do
      ENV['MOBSFSCAN_TEST_KEY'] = ' 45 '
      expect(get_positive_number_input('MOBSFSCAN_TEST_KEY', 900, 'timeout')).to eq(45)
    end

    it 'returns the default when the key is missing' do
      expect(get_positive_number_input('MOBSFSCAN_TEST_KEY', 900, 'timeout')).to eq(900)
    end

    it 'returns the default when the value is empty' do
      ENV['MOBSFSCAN_TEST_KEY'] = ''
      expect(get_positive_number_input('MOBSFSCAN_TEST_KEY', 900, 'timeout')).to eq(900)
    end
  end

  context 'negative path' do
    it 'aborts naming the label and the value' do
      ENV['MOBSFSCAN_TEST_KEY'] = '2.5'
      message = capture_abort { get_positive_number_input('MOBSFSCAN_TEST_KEY', 900, 'advance timeout') }
      expect(message).to eq("@@[error] Invalid advance timeout `2.5`. " \
                            "A positive whole number of seconds is expected.\n")
    end

    it 'aborts on zero' do
      ENV['MOBSFSCAN_TEST_KEY'] = '0'
      expect { get_positive_number_input('MOBSFSCAN_TEST_KEY', 900, 'timeout') }.to raise_error(SystemExit)
    end

    it 'aborts when the default itself is not positive' do
      expect { get_positive_number_input('MOBSFSCAN_TEST_KEY', 0, 'timeout') }.to raise_error(SystemExit)
    end

    it 'aborts on a nil default when the key is missing' do
      expect { get_positive_number_input('MOBSFSCAN_TEST_KEY', nil, 'timeout') }.to raise_error(SystemExit)
    end
  end
end

# ─── 10. get_config_path ──────────────────────────────────────────────────────
RSpec.describe '#get_config_path' do
  before { reset_inputs }
  after { reset_inputs }

  context 'positive path – no input given' do
    it 'returns nil so mobsfscan discovers .mobsf at the scan root itself' do
      expect(get_config_path('/tmp')).to be_nil
    end
  end

  context 'positive path – relative input' do
    it 'resolves against the source path' do
      Dir.mktmpdir do |source|
        config = File.join(source, '.mobsf')
        File.write(config, "ignore-rules:\n  - hardcoded_secret\n")
        ENV['AC_MOBSFSCAN_CONFIG_PATH'] = '.mobsf'
        expect(get_config_path(source)).to eq(config)
      end
    end
  end

  context 'negative path – file missing' do
    it 'aborts with a readable message' do
      Dir.mktmpdir do |source|
        ENV['AC_MOBSFSCAN_CONFIG_PATH'] = '.mobsf'
        expect(capture_abort { get_config_path(source) }).to include('does not exist')
      end
    end
  end
end

# ─── 11. get_extra_parameters ─────────────────────────────────────────────────
RSpec.describe '#get_extra_parameters' do
  before { reset_inputs }
  after { reset_inputs }

  context 'positive path' do
    it 'returns an empty array when nothing is set' do
      expect(get_extra_parameters).to eq([])
    end

    it 'splits the value with shell word rules' do
      ENV['AC_MOBSFSCAN_EXTRA_PARAMETERS'] = '-mp thread'
      expect(get_extra_parameters).to eq(%w[-mp thread])
    end

    it 'keeps a quoted argument as one token' do
      ENV['AC_MOBSFSCAN_EXTRA_PARAMETERS'] = '--config "my config"'
      expect(get_extra_parameters).to eq(['--config', 'my config'])
    end
  end

  context 'negative path – unbalanced quotes' do
    it 'aborts with a readable message' do
      ENV['AC_MOBSFSCAN_EXTRA_PARAMETERS'] = 'a "b'
      expect(capture_abort { get_extra_parameters }).to include('could not be parsed')
    end
  end
end

# ─── 12. get_scan_command ─────────────────────────────────────────────────────
RSpec.describe '#get_scan_command' do
  before do
    reset_inputs
    $venv_path = '/venv'
    $source_path = '/src/app'
    $scan_type = 'android'
    $config_path = nil
    $extra_parameters = []
  end
  after { reset_inputs }

  context 'positive path' do
    it 'uses the virtualenv entry point and the format flag' do
      command = get_scan_command('sarif', '/out/mobsf-source-code-analyze.sarif')
      expect(command[0]).to eq('/venv/bin/mobsfscan')
      expect(command).to include('--sarif')
    end

    it 'passes the type and the output file' do
      command = get_scan_command('json', '/out/mobsf-source-code-analyze.json')
      expect(command[command.index('--type'), 2]).to eq(%w[--type android])
      expect(command[command.index('-o'), 2]).to eq(['-o', '/out/mobsf-source-code-analyze.json'])
    end

    it 'always passes --no-fail' do
      expect(get_scan_command('json', '/out/r.json')).to include('--no-fail')
    end

    it 'keeps the scan path last' do
      expect(get_scan_command('json', '/out/r.json').last).to eq('/src/app')
    end

    it 'omits -c when no config file is resolved' do
      expect(get_scan_command('json', '/out/r.json')).not_to include('-c')
    end

    it 'passes -c when a config file is resolved' do
      $config_path = '/src/.mobsf'
      command = get_scan_command('json', '/out/r.json')
      expect(command[command.index('-c'), 2]).to eq(['-c', '/src/.mobsf'])
    end

    it 'keeps a path with spaces as a single argument' do
      $source_path = '/src/My App'
      expect(get_scan_command('json', '/out/r.json').last).to eq('/src/My App')
    end
  end

  context 'positive path – extra parameters are inert tokens' do
    it 'passes shell metacharacters through as plain arguments' do
      $extra_parameters = ['-mp', 'thread', '&&', 'rm', '-rf', '/']
      command = get_scan_command('json', '/out/r.json')
      expect(command).to include('&&')
      expect(command.shelljoin).not_to include(' && ')
    end
  end
end

# ─── 13. get_pip_install_command ──────────────────────────────────────────────
RSpec.describe '#get_pip_install_command' do
  before { reset_inputs }
  after { reset_inputs }

  context 'positive path – default index' do
    it 'pins the requested version' do
      command = get_pip_install_command('/venv', '1.0.0')
      expect(command[0]).to eq('/venv/bin/pip')
      expect(command).to include('mobsfscan==1.0.0')
      expect(command).not_to include('--no-index')
    end
  end

  context 'positive path – index configured through the environment' do
    it 'keeps the command free of index flags' do
      ENV['PIP_INDEX_URL'] = 'https://pypi.internal/simple'
      command = get_pip_install_command('/venv', '1.0.0')
      expect(command).not_to include('--index-url')
      expect(command).not_to include('--find-links')
    end
  end
end

# ─── 14. venv_environment ─────────────────────────────────────────────────────
RSpec.describe '#venv_environment' do
  context 'positive path' do
    it 'prepends the virtualenv bin directory to PATH' do
      expect(venv_environment('/venv')['PATH']).to start_with("/venv/bin#{File::PATH_SEPARATOR}")
    end

    it 'marks the virtualenv as active' do
      expect(venv_environment('/venv')['VIRTUAL_ENV']).to eq('/venv')
    end

    it 'clears the inherited Python paths so the system packages cannot leak in' do
      environment = venv_environment('/venv')
      expect(environment['PYTHONPATH']).to be_nil
      expect(environment['PYTHONHOME']).to be_nil
    end

    it 'keeps the runner PATH after the virtualenv bin directory' do
      original = ENV['PATH']
      ENV['PATH'] = '/usr/bin:/bin'
      expect(venv_environment('/venv')['PATH']).to eq("/venv/bin#{File::PATH_SEPARATOR}/usr/bin:/bin")
    ensure
      ENV['PATH'] = original
    end

    it 'turns off the pip version check' do
      expect(venv_environment('/venv')['PIP_DISABLE_PIP_VERSION_CHECK']).to eq('1')
    end
  end

  context 'negative path – PATH missing or empty' do
    it 'leaves only the virtualenv bin directory when PATH is missing' do
      original = ENV['PATH']
      ENV.delete('PATH')
      expect(venv_environment('/venv')['PATH']).to eq("/venv/bin#{File::PATH_SEPARATOR}")
    ensure
      ENV['PATH'] = original
    end

    it 'leaves only the virtualenv bin directory when PATH is empty' do
      original = ENV['PATH']
      ENV['PATH'] = ''
      expect(venv_environment('/venv')['PATH']).to eq("/venv/bin#{File::PATH_SEPARATOR}")
    ensure
      ENV['PATH'] = original
    end

    it 'builds a relative bin directory for a nil virtualenv path' do
      expect(venv_environment(nil)['PATH']).to start_with("/bin#{File::PATH_SEPARATOR}")
      expect(venv_environment(nil)['VIRTUAL_ENV']).to be_nil
    end
  end
end

# ─── 14a. get_python_executable ───────────────────────────────────────────────
RSpec.describe '#get_python_executable' do
  def stub_python(stdout_str, stderr_str, exit_code)
    calls = []
    allow(self).to receive(:run_command) do |*args|
      calls << args
      [stdout_str, stderr_str, exit_code]
    end
    calls
  end

  context 'positive path' do
    it 'asks python3 for its version without aborting on failure' do
      calls = stub_python("Python 3.12.1\n", '', 0)
      capture_stdout { expect(get_python_executable).to eq('python3') }
      expect(calls).to eq([[['python3', '-V'], true]])
    end

    it 'logs the version found' do
      stub_python("Python 3.12.1\n", '', 0)
      expect(capture_stdout { get_python_executable }).to include('Using python3 3.12.1')
    end

    it 'reads the version from stderr, where older Pythons print it' do
      stub_python('', "Python 3.11.4\n", 0)
      expect(capture_stdout { get_python_executable }).to include('Using python3 3.11.4')
    end

    it 'does not warn about a recent Python' do
      stub_python("Python 3.10.0\n", '', 0)
      expect(capture_stdout { get_python_executable }).not_to include('@@[warning]')
    end

    it 'warns about a Python older than 3.10 but carries on' do
      stub_python("Python 3.8.18\n", '', 0)
      log = capture_stdout { expect(get_python_executable).to eq('python3') }
      expect(log).to include('@@[warning] Python 3.8.18 is older than 3.10')
    end

    it 'carries on without a warning when the version cannot be read' do
      stub_python('', '', 0)
      log = capture_stdout { expect(get_python_executable).to eq('python3') }
      expect(log).to include('Using python3 ')
      expect(log).not_to include('@@[warning]')
    end
  end

  context 'negative path' do
    it 'aborts when python3 exits with an error' do
      stub_python('', 'python3: command not found', 127)
      message = nil
      capture_stdout { message = capture_abort { get_python_executable } }
      expect(message).to include('python3 was not found on this runner')
    end

    it 'raises SystemExit' do
      stub_python('', '', 1)
      expect { capture_stdout { silence_stderr { get_python_executable } } }.to raise_error(SystemExit)
    end
  end
end

# ─── 14b. create_virtualenv ───────────────────────────────────────────────────
RSpec.describe '#create_virtualenv' do
  def stub_venv(stderr_str, exit_code)
    calls = []
    allow(self).to receive(:run_command) do |*args|
      calls << args
      ['', stderr_str, exit_code]
    end
    calls
  end

  context 'positive path' do
    it 'runs python -m venv with the venv timeout and returns the path' do
      Dir.mktmpdir do |dir|
        venv = File.join(dir, 'mobsfscan-venv')
        calls = stub_venv('', 0)
        expect(create_virtualenv('python3', venv)).to eq(venv)
        expect(calls).to eq([[['python3', '-m', 'venv', venv], true, VENV_TIMEOUT]])
      end
    end

    it 'removes a leftover virtualenv first' do
      Dir.mktmpdir do |dir|
        venv = File.join(dir, 'mobsfscan-venv')
        FileUtils.mkdir_p(File.join(venv, 'bin'))
        File.write(File.join(venv, 'bin', 'stale'), 'x')
        stub_venv('', 0)
        create_virtualenv('python3', venv)
        expect(File.exist?(venv)).to be false
      end
    end
  end

  context 'negative path' do
    it 'aborts naming the path and the venv module, with stderr' do
      Dir.mktmpdir do |dir|
        venv = File.join(dir, 'mobsfscan-venv')
        stub_venv('No module named venv', 1)
        message = capture_abort { create_virtualenv('python3', venv) }
        expect(message).to include("Could not create a Python virtualenv at #{venv}")
        expect(message).to include('`venv` module')
        expect(message).to include('No module named venv')
      end
    end

    it 'raises SystemExit' do
      Dir.mktmpdir do |dir|
        stub_venv('', 1)
        expect { silence_stderr { create_virtualenv('python3', File.join(dir, 'venv')) } }
          .to raise_error(SystemExit)
      end
    end

    it 'raises on a nil virtualenv path before running anything' do
      calls = stub_venv('', 0)
      expect { create_virtualenv('python3', nil) }.to raise_error(TypeError)
      expect(calls).to be_empty
    end
  end
end

# ─── 15. get_install_failure_message ──────────────────────────────────────────
RSpec.describe '#get_install_failure_message' do
  context 'positive path – network failure' do
    it 'names the offline options instead of surfacing a pip error' do
      message = get_install_failure_message('1.0.0', 'Could not fetch URL: Temporary failure in name resolution')
      expect(message).to include('no usable outbound network access')
      expect(message).to include('PIP_FIND_LINKS')
    end
  end

  context 'positive path – incompatible interpreter' do
    it 'names the Python incompatibility' do
      message = get_install_failure_message('1.0.0', 'Requires-Python >=3.10')
      expect(message).to include('not compatible with the python3 version')
    end
  end

  context 'positive path – bad pin' do
    it 'names the version that was not found' do
      message = get_install_failure_message('9.9.9', 'ERROR: No matching distribution found for mobsfscan==9.9.9')
      expect(message).to include('9.9.9 was not found')
    end
  end

  context 'negative path – unrecognized output' do
    it 'falls back to a generic install failure' do
      expect(get_install_failure_message('1.0.0', 'something odd')).to include('Installing mobsfscan 1.0.0 failed')
    end
  end
end

# ─── 16. parse_report ─────────────────────────────────────────────────────────
RSpec.describe '#parse_report' do
  context 'positive path' do
    it 'returns the parsed report' do
      Dir.mktmpdir do |dir|
        path = File.join(dir, 'mobsf-source-code-analyze.json')
        File.write(path, JSON.dump(build_report({})))
        expect(parse_report(path)['mobsfscan_version']).to eq('1.0.0')
      end
    end
  end

  context 'negative path – report missing' do
    it 'aborts with a distinct message' do
      expect(capture_abort { parse_report('/nope/mobsf-source-code-analyze.json') }).to include('did not produce a report')
    end
  end

  context 'negative path – report unparseable' do
    it 'aborts with a distinct message' do
      Dir.mktmpdir do |dir|
        path = File.join(dir, 'mobsf-source-code-analyze.json')
        File.write(path, 'Traceback (most recent call last):')
        expect(capture_abort { parse_report(path) }).to include('could not be parsed')
      end
    end
  end
end

# ─── 17. check_scan_errors ────────────────────────────────────────────────────
RSpec.describe '#check_scan_errors' do
  context 'positive path – no errors' do
    it 'returns without printing anything' do
      expect(capture_stdout { check_scan_errors(build_report({})) }).to eq('')
    end
  end

  context 'positive path – recoverable error' do
    it 'logs a warning and continues' do
      log = capture_stdout { check_scan_errors(build_report({}, ['Failed to parse AndroidManifest.xml'])) }
      expect(log).to include('@@[warning]')
    end
  end

  context 'negative path – semgrep missing' do
    it 'aborts instead of reporting a clean scan' do
      message = nil
      capture_stdout do
        message = capture_abort do
          check_scan_errors(build_report({}, ['semgrep not found. Install with: pip install semgrep']))
        end
      end
      expect(message).to include('semgrep is missing')
    end
  end
end

# ─── 18. summarize_report ─────────────────────────────────────────────────────
RSpec.describe '#summarize_report' do
  context 'positive path – file level matches' do
    it 'counts every match, not just the rule' do
      summary = summarize_report(build_report('hardcoded_secret' => build_rule('WARNING', 2),
                                              'weak_cipher' => build_rule('ERROR', 1)))
      expect(summary[:findings]['WARNING']).to eq(2)
      expect(summary[:findings]['ERROR']).to eq(1)
      expect(summary[:total]).to eq(3)
      expect(summary[:highest]).to eq('ERROR')
    end
  end

  context 'positive path – rules without a file location' do
    it 'counts them as missing best practices' do
      summary = summarize_report(build_report('android_certificate_pinning' => build_rule('INFO', 0),
                                              'hardcoded_secret' => build_rule('WARNING', 1)))
      expect(summary[:best_practices]['INFO']).to eq(1)
      expect(summary[:findings]['INFO']).to eq(0)
      expect(summary[:totals]['INFO']).to eq(1)
      expect(summary[:highest]).to eq('WARNING')
    end
  end

  context 'positive path – empty report' do
    it 'reports no findings and no highest severity' do
      summary = summarize_report(build_report({}))
      expect(summary[:total]).to eq(0)
      expect(summary[:highest]).to be_nil
    end
  end

  context 'negative path – unknown severity' do
    it 'treats it as INFO rather than dropping the finding' do
      summary = summarize_report(build_report('odd_rule' => build_rule('CRITICAL', 1)))
      expect(summary[:findings]['INFO']).to eq(1)
    end
  end
end

# ─── 19. is_threshold_exceeded ────────────────────────────────────────────────
RSpec.describe '#is_threshold_exceeded' do
  let(:warnings_only) do
    summarize_report(build_report('hardcoded_secret' => build_rule('WARNING', 3),
                                  'android_certificate_pinning' => build_rule('INFO', 0)))
  end
  let(:with_error) { summarize_report(build_report('weak_cipher' => build_rule('ERROR', 1))) }
  let(:clean) { summarize_report(build_report({})) }

  context 'positive path – threshold not reached' do
    it 'passes normal findings when the gate is critical' do
      expect(is_threshold_exceeded(warnings_only, 'critical')).to be false
    end

    it 'passes everything when the threshold is none' do
      expect(is_threshold_exceeded(with_error, 'none')).to be false
    end

    it 'passes a clean report at every threshold' do
      SEVERITY_THRESHOLDS.each do |threshold|
        expect(is_threshold_exceeded(clean, threshold)).to be false
      end
    end
  end

  context 'negative path – threshold reached' do
    it 'fails on a critical finding at the critical gate' do
      expect(is_threshold_exceeded(with_error, 'critical')).to be true
    end

    it 'fails on a normal finding at the normal gate' do
      expect(is_threshold_exceeded(warnings_only, 'normal')).to be true
    end

    it 'fails on a low finding at the low gate' do
      expect(is_threshold_exceeded(warnings_only, 'low')).to be true
    end
  end
end

# ─── 20. get_step_outputs ─────────────────────────────────────────────────────
RSpec.describe '#get_step_outputs' do
  let(:summary) { summarize_report(build_report('weak_cipher' => build_rule('ERROR', 1))) }

  context 'positive path' do
    it 'exports the counts and the highest severity' do
      outputs = get_step_outputs(summary)
      expect(outputs['AC_MOBSFSCAN_FINDING_COUNT']).to eq(1)
      expect(outputs['AC_MOBSFSCAN_CRITICAL_COUNT']).to eq(1)
      expect(outputs['AC_MOBSFSCAN_WORST_LEVEL']).to eq('critical')
    end

    it 'exports no report path' do
      expect(get_step_outputs(summary).keys.grep(/REPORT_PATH/)).to be_empty
    end

    it 'reports NONE as the highest severity for a clean scan' do
      outputs = get_step_outputs(summarize_report(build_report({})))
      expect(outputs['AC_MOBSFSCAN_WORST_LEVEL']).to eq('none')
    end
  end
end

# ─── 20b. get_minimum_score ───────────────────────────────────────────────────
RSpec.describe '#get_minimum_score' do
  before { reset_inputs }
  after { reset_inputs }

  context 'positive path' do
    it 'defaults to 0' do
      expect(get_minimum_score()).to eq(0)
    end

    it 'reads a configured score' do
      ENV['AC_MOBSFSCAN_MIN_SCORE'] = '45'
      expect(get_minimum_score()).to eq(45)
    end

    it 'reads 100 as the strictest gate' do
      ENV['AC_MOBSFSCAN_MIN_SCORE'] = '100'
      expect(get_minimum_score()).to eq(100)
    end
  end

  context 'negative path' do
    it 'rejects a score above 100' do
      ENV['AC_MOBSFSCAN_MIN_SCORE'] = '120'
      expect(capture_abort { get_minimum_score() }).to include('between 0 and 100')
    end

    it 'rejects a non-numeric score' do
      ENV['AC_MOBSFSCAN_MIN_SCORE'] = 'high'
      expect(capture_abort { get_minimum_score() }).to include('between 0 and 100')
    end

    it 'rejects a fractional score' do
      ENV['AC_MOBSFSCAN_MIN_SCORE'] = '45.5'
      expect(capture_abort { get_minimum_score() }).to include('between 0 and 100')
    end

    it 'rejects exponent notation' do
      ENV['AC_MOBSFSCAN_MIN_SCORE'] = '1e2'
      expect(capture_abort { get_minimum_score() }).to include('between 0 and 100')
    end
  end
end

# ─── 20c. get_gate_failure ────────────────────────────────────────────────────
RSpec.describe '#get_gate_failure' do
  let(:with_error) { summarize_report(build_report('weak_cipher' => build_rule('ERROR', 1))) }
  let(:clean) { summarize_report(build_report({})) }
  let(:scored) { summarize_mobsf_report('appsec' => { 'security_score' => 30, 'warning' => [{}] }) }

  context 'positive path – pipeline continues' do
    it 'passes a clean report with the score gate at its default' do
      expect(get_gate_failure(clean, 'low', 0, 'mobsfscan')).to be_nil
    end

    it 'passes a score at the minimum' do
      expect(get_gate_failure(scored, 'none', 30, 'MobSF')).to be_nil
    end

    it 'passes any score when the gate is 0' do
      expect(get_gate_failure(scored, 'none', 0, 'MobSF')).to be_nil
    end

    it 'skips the score gate when the report carries no score' do
      expect(get_gate_failure(clean, 'none', 100, 'mobsfscan')).to be_nil
    end
  end

  context 'negative path – pipeline breaks' do
    it 'breaks on the level gate' do
      expect(get_gate_failure(with_error, 'critical', 0, 'mobsfscan'))
        .to include('`critical` finding or worse')
    end

    it 'breaks on the score gate while the level gate is none' do
      expect(get_gate_failure(scored, 'none', 50, 'MobSF'))
        .to include('30 is below the required 50')
    end
  end
end

# ─── 21. get_scan_mode ────────────────────────────────────────────────────────
RSpec.describe '#get_scan_mode' do
  before { reset_inputs }
  after { reset_inputs }

  context 'positive path' do
    it 'defaults to light, which needs nothing on the runner' do
      expect(get_scan_mode).to eq('light')
    end

    it 'accepts advance' do
      ENV['AC_MOBSFSCAN_SCAN_MODE'] = 'Advance'
      expect(get_scan_mode).to eq('advance')
    end
  end

  context 'negative path – unsupported value' do
    it 'aborts and names the supported values' do
      ENV['AC_MOBSFSCAN_SCAN_MODE'] = 'deep'
      message = capture_abort { get_scan_mode }
      expect(message).to include('deep')
      expect(message).to include('advance')
    end
  end
end

# ─── 22. get_mobsf_prefix ─────────────────────────────────────────────────────
RSpec.describe '#get_mobsf_prefix' do
  before { reset_inputs }
  after { reset_inputs }

  def with_manifest(dir)
    File.write(File.join(dir, 'appcircle-mobsf-manifest.json'),
               JSON.dump({ 'mobsfVersion' => '4.5.2', 'listenPort' => 8000, 'prefix' => dir }))
  end

  context 'positive path' do
    it 'uses MOBSF_HOME when it holds a manifest' do
      Dir.mktmpdir do |prefix|
        with_manifest(prefix)
        ENV['MOBSF_HOME'] = prefix
        expect(get_mobsf_prefix).to eq(prefix)
      end
    end
  end

  context 'negative path – nothing provisioned' do
    it 'returns nil when MOBSF_HOME holds no manifest' do
      Dir.mktmpdir do |prefix|
        ENV['MOBSF_HOME'] = prefix
        expect(get_mobsf_prefix).to be_nil
      end
    end
  end
end

# ─── 22b. get_mobsf_control ───────────────────────────────────────────────────
RSpec.describe '#get_mobsf_control' do
  before { reset_inputs }
  after { reset_inputs }

  def install_control(dir)
    FileUtils.mkdir_p(dir)
    path = File.join(dir, 'mobsf-control.sh')
    File.write(path, "#!/bin/sh\nexit 0\n")
    FileUtils.chmod(0o755, path)
    path
  end

  context 'positive path – found on the runner' do
    it 'finds the script in a scripts/ directory beside the prefix' do
      Dir.mktmpdir do |root|
        prefix = File.join(root, 'appcircle/mobsf')
        FileUtils.mkdir_p(prefix)
        expected = install_control(File.join(root, 'appcircle/scripts'))
        expect(get_mobsf_control(prefix)).to eq(expected)
      end
    end

    it 'finds the script under the prefix itself' do
      Dir.mktmpdir do |root|
        prefix = File.join(root, 'mobsf')
        FileUtils.mkdir_p(prefix)
        expected = install_control(File.join(prefix, 'scripts'))
        expect(get_mobsf_control(prefix)).to eq(expected)
      end
    end

    it 'finds the script from the step working directory when the prefix has none' do
      Dir.mktmpdir do |root|
        prefix = File.join(root, 'elsewhere/mobsf')
        FileUtils.mkdir_p(prefix)
        $step_temp = File.join(root, 'runner/work/step_tmp')
        FileUtils.mkdir_p($step_temp)
        expected = install_control(File.join(root, 'runner/scripts'))
        expect(get_mobsf_control(prefix)).to eq(expected)
      end
    end

  end

  context 'negative path' do
    it 'returns nil when the script is nowhere to be found' do
      Dir.mktmpdir do |root|
        prefix = File.join(root, 'a/b/c/mobsf')
        FileUtils.mkdir_p(prefix)
        $step_temp = prefix
        expect(get_mobsf_control(prefix)).to be_nil
      end
    end
  end
end

# ─── 23. detect_source_layout ─────────────────────────────────────────────────
RSpec.describe '#detect_source_layout' do
  def studio_project(root, nested: false)
    base = nested ? File.join(root, 'MyApp') : root
    FileUtils.mkdir_p(File.join(base, 'app/src/main/java/com/example'))
    File.write(File.join(base, 'app/src/main/AndroidManifest.xml'), '<manifest/>')
    root
  end

  context 'positive path – Android Studio layout' do
    it 'detects it at the archive root' do
      Dir.mktmpdir { |root| expect(detect_source_layout(studio_project(root))).to eq('studio') }
    end

    it 'detects it one level down, the way MobSF relaxes the check' do
      Dir.mktmpdir { |root| expect(detect_source_layout(studio_project(root, nested: true))).to eq('studio') }
    end

    it 'accepts a Kotlin only source set' do
      Dir.mktmpdir do |root|
        FileUtils.mkdir_p(File.join(root, 'app/src/main/kotlin'))
        File.write(File.join(root, 'app/src/main/AndroidManifest.xml'), '<manifest/>')
        expect(detect_source_layout(root)).to eq('studio')
      end
    end
  end

  context 'positive path – Eclipse layout' do
    it 'detects a manifest beside src/' do
      Dir.mktmpdir do |root|
        FileUtils.mkdir_p(File.join(root, 'src'))
        File.write(File.join(root, 'AndroidManifest.xml'), '<manifest/>')
        expect(detect_source_layout(root)).to eq('eclipse')
      end
    end
  end

  context 'positive path – iOS layout' do
    it 'detects an xcodeproj' do
      Dir.mktmpdir do |root|
        FileUtils.mkdir_p(File.join(root, 'MyApp.xcodeproj'))
        expect(detect_source_layout(root)).to eq('ios')
      end
    end
  end

  context 'negative path – layout MobSF cannot read' do
    it 'returns nil for a bare source tree' do
      Dir.mktmpdir do |root|
        FileUtils.mkdir_p(File.join(root, 'src/main/java'))
        expect(detect_source_layout(root)).to be_nil
      end
    end

    it 'returns nil for a manifest with no source set' do
      Dir.mktmpdir do |root|
        FileUtils.mkdir_p(File.join(root, 'app/src/main'))
        File.write(File.join(root, 'app/src/main/AndroidManifest.xml'), '<manifest/>')
        expect(detect_source_layout(root)).to be_nil
      end
    end
  end
end

# ─── 24. create_source_zip ────────────────────────────────────────────────────
RSpec.describe '#create_source_zip' do
  before { reset_inputs }
  after { reset_inputs }

  it 'archives the tree and leaves out the excluded directories' do
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p(File.join(root, 'app/src/main/java'))
      File.write(File.join(root, 'app/src/main/java/Main.java'), 'class Main {}')
      FileUtils.mkdir_p(File.join(root, '.git'))
      File.write(File.join(root, '.git/config'), 'noise')
      FileUtils.mkdir_p(File.join(root, 'node_modules/left-pad'))
      File.write(File.join(root, 'node_modules/left-pad/index.js'), 'noise')

      Dir.mktmpdir do |out|
        zip_path = File.join(out, 'source.zip')
        capture_stdout { create_source_zip(root, zip_path) }
        expect(File.file?(zip_path)).to be true

        listing, = Open3.capture2('python3', '-c',
                                  'import sys,zipfile;print("\n".join(zipfile.ZipFile(sys.argv[1]).namelist()))',
                                  zip_path)
        expect(listing).to include('app/src/main/java/Main.java')
        expect(listing).not_to include('.git/config')
        expect(listing).not_to include('node_modules')
      end
    end
  end
end

# ─── 25. get_advance_scan_command ─────────────────────────────────────────────
RSpec.describe '#get_advance_scan_command' do
  let(:command) { get_advance_scan_command('/scripts/mobsf-control.sh', '/prefix', '/tmp/s.zip', '/tmp/r.json', 1800) }

  context 'positive path' do
    it 'drives mobsf-control.sh rather than the MobSF REST API' do
      expect(command[0]).to eq('/scripts/mobsf-control.sh')
      expect(command[command.index('--action'), 2]).to eq(%w[--action scan])
    end

    it 'passes the archive, prefix, output and timeout' do
      expect(command[command.index('--file'), 2]).to eq(['--file', '/tmp/s.zip'])
      expect(command[command.index('--prefix'), 2]).to eq(['--prefix', '/prefix'])
      expect(command[command.index('--output'), 2]).to eq(['--output', '/tmp/r.json'])
      expect(command[command.index('--scan-timeout'), 2]).to eq(['--scan-timeout', '1800'])
    end
  end
end

# ─── 26. get_advance_failure_message ──────────────────────────────────────────
RSpec.describe '#get_advance_failure_message' do
  context 'positive path – documented exit codes' do
    it 'points an incomplete installation at setup-mobsf.sh' do
      expect(get_advance_failure_message(3, '')).to include('setup-mobsf.sh')
    end

    it 'calls a usage error a step bug' do
      expect(get_advance_failure_message(2, '')).to include('step bug')
    end

    it 'reports a runtime failure with the tool output' do
      expect(get_advance_failure_message(1, 'boom')).to include('boom')
    end
  end
end

# ─── 27. summarize_mobsf_report ───────────────────────────────────────────────
RSpec.describe '#summarize_mobsf_report' do
  def appsec_report(appsec)
    { 'appsec' => appsec }
  end

  let(:summary) do
    summarize_mobsf_report(appsec_report(
                             'security_score' => 67,
                             'high' => [{ 'title' => 'a' }],
                             'warning' => [{ 'title' => 'b' }, { 'title' => 'c' }],
                             'info' => [{ 'title' => 'd' }],
                             'secure' => [{ 'title' => 'e' }],
                             'hotspot' => [{ 'title' => 'f' }],
                             'total_trackers' => 3
                           ))
  end

  context 'positive path' do
    it 'maps high onto ERROR, warning onto WARNING and info onto INFO' do
      expect(summary[:findings]['ERROR']).to eq(1)
      expect(summary[:findings]['WARNING']).to eq(2)
      expect(summary[:findings]['INFO']).to eq(1)
    end

    it 'keeps the security score and tracker count' do
      expect(summary[:security_score]).to eq(67)
      expect(summary[:trackers]).to eq(3)
    end

    it 'counts secure and hotspot separately, outside the total' do
      expect(summary[:extras]['secure']).to eq(1)
      expect(summary[:extras]['hotspot']).to eq(1)
      expect(summary[:total]).to eq(4)
    end

    it 'produces the same shape the shared gate reads' do
      expect(summary[:highest]).to eq('ERROR')
      expect(is_threshold_exceeded(summary, 'critical')).to be true
      expect(is_threshold_exceeded(summary, 'none')).to be false
    end
  end

  context 'negative path – nothing reported' do
    it 'treats an empty appsec as a clean scan' do
      summary = summarize_mobsf_report(appsec_report({}))
      expect(summary[:total]).to eq(0)
      expect(summary[:highest]).to be_nil
    end

    it 'does not fail the gate on secure or hotspot entries alone' do
      summary = summarize_mobsf_report(appsec_report('secure' => [{}], 'hotspot' => [{}]))
      expect(is_threshold_exceeded(summary, 'low')).to be false
    end
  end
end

# ─── Fake MobSF Runner Helper ─────────────────────────────────────────────────
def plant_fake_mobsf(workspace, report, exit_code)
  prefix = File.join(workspace, 'mobsf')
  FileUtils.mkdir_p(prefix)
  File.write(File.join(prefix, 'appcircle-mobsf-manifest.json'),
             JSON.dump({ 'schemaVersion' => 1, 'mobsfVersion' => '4.5.2',
                         'listenPort' => 8000, 'prefix' => prefix }))

  scripts = File.join(workspace, 'scripts')
  FileUtils.mkdir_p(scripts)
  control = File.join(scripts, 'mobsf-control.sh')
  payload = File.join(workspace, 'canned-report.json')
  File.write(payload, JSON.dump(report)) if report

  File.write(control, <<~SH)
    #!/bin/sh
    echo "$@" > "#{workspace}/last-args"
    output=""
    file=""
    while [ $# -gt 0 ]; do
      case "$1" in
        --output) output="$2"; shift 2 ;;
        --file) file="$2"; shift 2 ;;
        *) shift ;;
      esac
    done
    cp "$file" "#{workspace}/received.zip" 2>/dev/null
    if [ #{exit_code} -ne 0 ]; then
      echo "fake mobsf failure" >&2
      exit #{exit_code}
    fi
    cp "#{payload}" "$output"
    echo "[MobSF] AppSec summary written"
    exit 0
  SH
  FileUtils.chmod(0o755, control)

  return prefix
end

def mobsf_report(high: 0, warning: 0, info: 0, secure: 0, hotspot: 0, score: 67)
  entries = ->(count) { Array.new(count) { |i| { 'title' => "finding #{i}", 'section' => 'code' } } }
  {
    'appsec' => {
      'security_score' => score,
      'high' => entries.call(high),
      'warning' => entries.call(warning),
      'info' => entries.call(info),
      'secure' => entries.call(secure),
      'hotspot' => entries.call(hotspot),
      'total_trackers' => 0
    }
  }
end

# ─── 28. End to end ───────────────────────────────────────────────────────────
RSpec.describe 'main.rb end to end' do
  before { skip 'set MOBSFSCAN_E2E=1 to run the end to end tests' unless e2e_enabled? }

  context 'positive path – Android source' do
    it 'reports findings with file, line, rule id, severity and CWE/MASVS references' do
      run_main('android') do |result|
        expect(result[:success]).to be(true), "step failed:\n#{result[:stdout]}\n#{result[:stderr]}"
        expect(result[:stdout]).not_to include('semgrep not found')

        report = read_json_report(result, 'mobsf-source-code-analyze.json')
        expect(report['errors']).to be_empty

        matched = report['results'].reject { |_id, detail| (detail['files'] || []).empty? }
        expect(matched).not_to be_empty

        detail = matched.values.first
        finding = detail['files'].first
        expect(finding['file_path']).not_to be_nil
        expect(finding['match_lines'].first).to be > 0
        expect(detail['metadata']['severity']).not_to be_nil
        expect(detail['metadata']['cwe']).not_to be_nil
        expect(detail['metadata']['masvs']).not_to be_nil
      end
    end
  end

  context 'positive path – iOS source' do
    it 'reports findings from the Swift sample' do
      run_main('ios') do |result|
        expect(result[:success]).to be(true), "step failed:\n#{result[:stdout]}\n#{result[:stderr]}"
        matched = read_json_report(result, 'mobsf-source-code-analyze.json')['results']
                  .reject { |_id, detail| (detail['files'] || []).empty? }
        expect(matched).not_to be_empty
        expect(matched.keys.any? { |id| id.start_with?('ios_') }).to be true
      end
    end
  end

  context 'positive path – report publishing' do
    it 'publishes the SARIF and JSON reports as artifacts under their own names' do
      run_main('android') do |result|
        expect(result[:success]).to be true
        expect(File.file?(File.join(result[:output_dir], 'mobsf-source-code-analyze.json'))).to be true
        expect(File.file?(File.join(result[:output_dir], 'mobsf-source-code-analyze.sarif'))).to be true

        sarif = read_json_report(result, 'mobsf-source-code-analyze.sarif')
        expect(sarif['version']).to eq('2.1.0')
        expect(sarif['runs'].first['results']).not_to be_empty

        expect(result[:outputs].keys.grep(/REPORT_PATH/)).to be_empty
        expect(result[:outputs]['AC_MOBSFSCAN_FINDING_COUNT'].to_i).to be > 0
        expect(%w[critical normal low]).to include(result[:outputs]['AC_MOBSFSCAN_WORST_LEVEL'])
      end
    end

    it 'does not publish the JSON report when only SARIF is requested' do
      run_main('android', 'AC_MOBSFSCAN_OUTPUT_FORMATS' => 'sarif') do |result|
        expect(result[:success]).to be true
        expect(File.file?(File.join(result[:output_dir], 'mobsf-source-code-analyze.sarif'))).to be true
        expect(File.exist?(File.join(result[:output_dir], 'mobsf-source-code-analyze.json'))).to be false
      end
    end

    it 'publishes only SARIF by default' do
      run_main('android', 'AC_MOBSFSCAN_OUTPUT_FORMATS' => nil) do |result|
        expect(result[:success]).to be true
        expect(File.file?(File.join(result[:output_dir], 'mobsf-source-code-analyze.sarif'))).to be true
        expect(File.exist?(File.join(result[:output_dir], 'mobsf-source-code-analyze.json'))).to be false
      end
    end
  end

  context 'positive path – AC_TEMP_DIR fallback' do
    it 'completes a scan with only AC_TEMP_DIR set' do
      run_main('android', 'AC_STEP_TEMP' => nil) do |result|
        expect(result[:success]).to be(true), "step failed:\n#{result[:stdout]}\n#{result[:stderr]}"
        expect(File.file?(File.join(result[:output_dir], 'mobsf-source-code-analyze.json'))).to be true
      end
    end
  end

  context 'positive path – scan type override' do
    it 'honors an explicit ios override on Android source' do
      run_main('android', 'AC_MOBSFSCAN_SCAN_TYPE' => 'ios') do |result|
        expect(result[:success]).to be true
        expect(read_json_report(result, 'mobsf-source-code-analyze.json')['results']).to be_empty
      end
    end
  end

  context 'positive path – clean project' do
    it 'passes and still produces a report' do
      run_main('clean') do |result|
        expect(result[:success]).to be(true), "step failed:\n#{result[:stdout]}\n#{result[:stderr]}"
        expect(File.file?(File.join(result[:output_dir], 'mobsf-source-code-analyze.json'))).to be true
        matched = read_json_report(result, 'mobsf-source-code-analyze.json')['results']
                  .reject { |_id, detail| (detail['files'] || []).empty? }
        expect(matched).to be_empty
        expect(result[:outputs]['AC_MOBSFSCAN_CRITICAL_COUNT']).to eq('0')
      end
    end
  end

  context 'positive path – suppression' do
    it 'drops a single finding suppressed with an inline mobsf-ignore comment' do
      run_main('android') do |result|
        expect(result[:success]).to be(true), "step failed:\n#{result[:stdout]}\n#{result[:stderr]}"
        reported = read_json_report(result, 'mobsf-source-code-analyze.json')['results'].values
                   .flat_map { |detail| detail['files'] || [] }
                   .map { |match| File.basename(match['file_path']) }
        expect(reported).not_to include('SuppressedCode.java')
      end
    end

    it 'drops the rules listed in a .mobsf config' do
      Dir.mktmpdir do |repo|
        FileUtils.cp_r(File.join(SAMPLE_PROJECTS, 'android'), repo)
        File.write(File.join(repo, 'android', '.mobsf'),
                   "ignore-rules:\n  - hardcoded_api_key\n  - hardcoded_password\n  - hardcoded_secret\n")
        run_main('android', 'AC_REPOSITORY_DIR' => repo) do |result|
          expect(result[:success]).to be true
          rules = read_json_report(result, 'mobsf-source-code-analyze.json')['results'].keys
          expect(rules).not_to include('hardcoded_api_key')
          expect(rules).not_to include('hardcoded_password')
        end
      end
    end
  end

  context 'negative path – severity threshold' do
    it 'fails the build at the default critical gate' do
      run_main('android', 'AC_MOBSFSCAN_SEVERITY_THRESHOLD' => nil) do |result|
        expect(result[:success]).to be false
        expect(result[:stdout] + result[:stderr]).to include('`critical` finding or worse')
        expect(result[:outputs]['AC_MOBSFSCAN_WORST_LEVEL']).to eq('critical')
      end
    end

    it 'fails at the normal gate and still publishes the report' do
      run_main('android', 'AC_MOBSFSCAN_SEVERITY_THRESHOLD' => 'normal') do |result|
        expect(result[:success]).to be false
        expect(result[:stdout] + result[:stderr]).to include('breaks the')
        expect(File.file?(File.join(result[:output_dir], 'mobsf-source-code-analyze.json'))).to be true
      end
    end

    it 'reports without failing when the threshold is none' do
      run_main('android', 'AC_MOBSFSCAN_SEVERITY_THRESHOLD' => 'none') do |result|
        expect(result[:success]).to be true
        expect(result[:outputs]['AC_MOBSFSCAN_FINDING_COUNT'].to_i).to be > 0
      end
    end
  end

  context 'positive path – pinned version' do
    it 'installs exactly the pinned version' do
      run_main('clean', 'AC_MOBSFSCAN_VERSION' => '0.4.5') do |result|
        expect(result[:success]).to be(true), "step failed:\n#{result[:stdout]}\n#{result[:stderr]}"
        expect(result[:stdout]).to match(/mobsfscan 0\.4\.5 is ready/)
        expect(result[:stdout]).not_to match(/@@\[warning\] Requested mobsfscan/)
      end
    end
  end

  context 'negative path – install failures' do
    it 'reports a bad pin with an actionable message' do
      run_main('clean', 'AC_MOBSFSCAN_VERSION' => '99.99.99') do |result|
        expect(result[:success]).to be false
        expect(result[:stdout] + result[:stderr])
          .to match(/was not found on the configured package index|no usable outbound network access/)
      end
    end

    it 'reports an unreachable PIP_INDEX_URL with an actionable message' do
      run_main('clean', 'PIP_INDEX_URL' => 'https://pypi.invalid-host.example/simple') do |result|
        expect(result[:success]).to be false
        expect(result[:stdout] + result[:stderr])
          .to match(/no usable outbound network access|was not found on the configured package index/)
      end
    end
  end

  context 'negative path – bad input' do
    it 'fails on a missing source path before installing anything' do
      run_main('does-not-exist') do |result|
        expect(result[:success]).to be false
        expect(result[:stdout] + result[:stderr]).to include('does not exist')
        expect(result[:stdout]).not_to include('Installing mobsfscan')
      end
    end
  end
end

# ─── 29. End to end – advance mode ────────────────────────────────────────────
RSpec.describe 'main.rb advance mode end to end' do
  before { skip 'set MOBSFSCAN_E2E=1 to run the end to end tests' unless e2e_enabled? }

  context 'positive path – MobSF provisioned on the runner' do
    it 'zips the source, drives mobsf-control.sh and reports the advance result' do
      run_main('studio', { 'AC_MOBSFSCAN_SCAN_MODE' => 'advance' },
               { report: mobsf_report(warning: 2, info: 1, secure: 3) }) do |result|
        expect(result[:success]).to be(true), "step failed:\n#{result[:stdout]}\n#{result[:stderr]}"
        expect(result[:outputs]['AC_MOBSFSCAN_SCAN_MODE_USED']).to eq('advance')
        expect(result[:outputs]['AC_MOBSFSCAN_SECURITY_SCORE']).to eq('67')
        expect(result[:outputs]['AC_MOBSFSCAN_NORMAL_COUNT']).to eq('2')
        expect(result[:outputs]['AC_MOBSFSCAN_WORST_LEVEL']).to eq('normal')
        expect(File.file?(File.join(result[:output_dir], 'mobsf-source-code-analyze.json'))).to be true

        expect(result[:stdout]).not_to include('Installing mobsfscan')
      end
    end

    it 'discovers the control script and passes the documented arguments with a real zip' do
      run_main('studio',
               { 'AC_MOBSFSCAN_SCAN_MODE' => 'advance', 'AC_MOBSFSCAN_ADVANCE_TIMEOUT' => '1234' },
               { report: mobsf_report }) do |result|
        expect(result[:success]).to be(true), "step failed:\n#{result[:stdout]}\n#{result[:stderr]}"

        expect(result[:mobsf_args]).to include('--action scan')
        expect(result[:mobsf_args]).to include('--scan-timeout 1234')
        expect(result[:mobsf_args]).to match(%r{--prefix \S+/mobsf})

        listing, = Open3.capture2('python3', '-c',
                                  'import sys,zipfile;print("\\n".join(zipfile.ZipFile(sys.argv[1]).namelist()))',
                                  result[:mobsf_zip])
        expect(listing).to include('app/src/main/AndroidManifest.xml')
        expect(listing).to include('app/src/main/java/com/example/studio/MainActivity.java')
      end
    end

    it 'fails the build when MobSF findings breach the threshold' do
      run_main('studio',
               { 'AC_MOBSFSCAN_SCAN_MODE' => 'advance', 'AC_MOBSFSCAN_SEVERITY_THRESHOLD' => 'critical' },
               { report: mobsf_report(high: 1, score: 30) }) do |result|
        expect(result[:success]).to be false
        expect(result[:stdout] + result[:stderr]).to include('breaks the')
        expect(File.file?(File.join(result[:output_dir], 'mobsf-source-code-analyze.json'))).to be true
      end
    end
  end

  context 'positive path – falls back to the light scan' do
    it 'falls back when no MobSF installation is present' do
      run_main('android', 'AC_MOBSFSCAN_SCAN_MODE' => 'advance') do |result|
        expect(result[:success]).to be(true), "step failed:\n#{result[:stdout]}\n#{result[:stderr]}"
        expect(result[:stdout]).to include('No MobSF installation found')
        expect(result[:outputs]['AC_MOBSFSCAN_SCAN_MODE_USED']).to be_nil
        expect(File.file?(File.join(result[:output_dir], 'mobsf-source-code-analyze.json'))).to be true
      end
    end

    it 'falls back when the source layout is one MobSF cannot read' do
      run_main('android', { 'AC_MOBSFSCAN_SCAN_MODE' => 'advance' },
               { report: mobsf_report }) do |result|
        expect(result[:success]).to be true
        expect(result[:stdout]).to include('does not look like an Android or iOS project')
        expect(File.file?(File.join(result[:output_dir], 'mobsf-source-code-analyze.json'))).to be true
      end
    end

    it 'falls back when the installation is incomplete (exit code 3)' do
      run_main('studio', { 'AC_MOBSFSCAN_SCAN_MODE' => 'advance' },
               { exit_code: 3 }) do |result|
        expect(result[:success]).to be true
        expect(result[:stdout]).to include('setup-mobsf.sh')
        expect(result[:stdout]).to include('Falling back to the light scan')
      end
    end

    it 'falls back when the report carries no appsec section' do
      run_main('studio', { 'AC_MOBSFSCAN_SCAN_MODE' => 'advance' },
               { report: { 'type' => 'ios' } }) do |result|
        expect(result[:success]).to be true
        expect(result[:stdout]).to include('no `appsec` section')
        expect(result[:stdout]).to include('type: ios')
      end
    end
  end

  context 'negative path – runtime failure' do
    it 'fails the build when the MobSF scan itself breaks' do
      run_main('studio', { 'AC_MOBSFSCAN_SCAN_MODE' => 'advance' },
               { exit_code: 1 }) do |result|
        expect(result[:success]).to be false
        expect(result[:stdout] + result[:stderr]).to include('The MobSF scan failed')
      end
    end
  end
end

# ─── 29. Empty and nil inputs ─────────────────────────────────────────────────
# An input the runner passes as an empty string behaves like an unset one.
RSpec.describe 'empty and nil inputs' do
  before { reset_inputs }
  after { reset_inputs }

  it '#env_has_key raises TypeError for a nil key' do
    expect { env_has_key(nil) }.to raise_error(TypeError)
  end

  it '#env_default returns an empty string, not the default, for a whitespace-only value' do
    ENV['AC_MOBSFSCAN_SCAN_TYPE'] = '   '
    expect(env_default('AC_MOBSFSCAN_SCAN_TYPE', 'auto')).to eq('')
  end

  it '#get_step_temp falls back to AC_TEMP_DIR when AC_STEP_TEMP is empty' do
    ENV['AC_STEP_TEMP'] = ''
    ENV['AC_TEMP_DIR'] = '/tmp/build-temp'
    expect(get_step_temp).to eq('/tmp/build-temp/appcircle_mobsfscan')
  end

  it '#get_step_temp aborts when both variables are empty' do
    ENV['AC_STEP_TEMP'] = ''
    ENV['AC_TEMP_DIR'] = ''
    expect(capture_abort { get_step_temp }).to include('Missing AC_STEP_TEMP or AC_TEMP_DIR.')
  end

  it '#abort_script still aborts on a nil message' do
    expect(capture_abort { abort_script(nil) }).to eq("@@[error] \n")
  end

  it '#mask_secrets returns an empty string for nil' do
    ENV['PIP_INDEX_URL'] = 'https://user:token@pypi.internal/simple'
    expect(mask_secrets(nil)).to eq('')
  end

  it '#mask_secrets ignores an empty PIP_INDEX_URL' do
    ENV['PIP_INDEX_URL'] = ''
    expect(mask_secrets('pip install')).to eq('pip install')
  end

  it '#get_source_path uses the repository directory when the input is empty' do
    Dir.mktmpdir do |repo|
      $repository_path = repo
      ENV['AC_MOBSFSCAN_SOURCE_PATH'] = ''
      expect(get_source_path).to eq(File.expand_path(repo))
    end
  end

  it '#get_source_path raises when neither the input nor the repository is set' do
    expect { get_source_path }.to raise_error(TypeError)
  end

  it '#get_scan_type falls back to auto when the input is empty' do
    ENV['AC_MOBSFSCAN_SCAN_TYPE'] = ''
    expect(get_scan_type).to eq('auto')
  end

  it '#get_severity_threshold falls back to critical when the input is empty' do
    ENV['AC_MOBSFSCAN_SEVERITY_THRESHOLD'] = ''
    expect(get_severity_threshold).to eq('critical')
  end

  it '#get_scan_mode falls back to light when the input is empty' do
    ENV['AC_MOBSFSCAN_SCAN_MODE'] = ''
    expect(get_scan_mode).to eq('light')
  end

  it '#get_minimum_score falls back to 0 when the input is empty' do
    ENV['AC_MOBSFSCAN_MIN_SCORE'] = ''
    expect(get_minimum_score).to eq(0)
  end

  it '#get_minimum_score aborts on a negative score' do
    ENV['AC_MOBSFSCAN_MIN_SCORE'] = '-1'
    expect(capture_abort { get_minimum_score }).to include('Invalid minimum security score `-1`')
  end

  it '#get_output_formats falls back to sarif when the input is empty' do
    ENV['AC_MOBSFSCAN_OUTPUT_FORMATS'] = ''
    expect(get_output_formats).to eq(%w[sarif])
  end

  it '#get_config_path returns nil when the input is empty' do
    ENV['AC_MOBSFSCAN_CONFIG_PATH'] = ''
    expect(get_config_path('/tmp')).to be_nil
  end

  it '#get_config_path raises on a nil source path with a relative input' do
    ENV['AC_MOBSFSCAN_CONFIG_PATH'] = '.mobsf'
    expect { get_config_path(nil) }.to raise_error(TypeError)
  end

  it '#get_extra_parameters returns no arguments when the input is empty' do
    ENV['AC_MOBSFSCAN_EXTRA_PARAMETERS'] = ''
    expect(get_extra_parameters).to eq([])
  end

  it '#get_extra_parameters returns no arguments for a whitespace-only input' do
    ENV['AC_MOBSFSCAN_EXTRA_PARAMETERS'] = '   '
    expect(get_extra_parameters).to eq([])
  end
end

# ─── 30. ENV validation (subprocess) ──────────────────────────────────────────
# main.rb runs in a child process against the fake python3 from
# plant_fake_python, so the light scan completes without the real toolchain.
RSpec.describe 'ENV validation' do
  def log_of(result)
    result[:stdout] + result[:stderr]
  end

  context 'baseline' do
    it 'completes the light scan against the fake toolchain' do
      run_step do |result|
        expect(result[:success]).to be(true), log_of(result)
        expect(result[:stdout]).to include('Using python3 3.12.1')
        expect(result[:stdout]).to include('mobsfscan found nothing that breaks the pipeline')
      end
    end
  end

  context 'AC_OUTPUT_DIR' do
    it 'publishes the report when set' do
      run_step do |result|
        expect(result[:success]).to be(true), log_of(result)
        expect(result[:stdout]).to include("Publishing mobsf-source-code-analyze.sarif to #{result[:output_dir]}")
        expect(File.file?(File.join(result[:output_dir], 'mobsf-source-code-analyze.sarif'))).to be true
      end
    end

    it 'warns and still succeeds when missing, without publishing the report' do
      run_step({ 'AC_OUTPUT_DIR' => nil }) do |result|
        expect(result[:success]).to be(true), log_of(result)
        expect(result[:stdout]).to include('@@[warning] AC_OUTPUT_DIR is not set, the reports are not published')
        expect(Dir.children(result[:output_dir])).to be_empty
        expect(result[:outputs]['AC_MOBSFSCAN_WORST_LEVEL']).to eq('none')
      end
    end

    it 'fails with a non-zero exit when empty' do
      run_step({ 'AC_OUTPUT_DIR' => '' }) do |result|
        expect(result[:success]).to be false
        expect(result[:stderr]).to match(/@@\[error\] No such file or directory/)
        expect(result[:outputs]).to be_empty
      end
    end

    it 'is not needed when AC_MOBSFSCAN_SAVE_REPORT is false' do
      run_step({ 'AC_OUTPUT_DIR' => '', 'AC_MOBSFSCAN_SAVE_REPORT' => 'false' }) do |result|
        expect(result[:success]).to be(true), log_of(result)
        expect(result[:stdout]).not_to include('Publishing')
      end
    end
  end

  context 'AC_ENV_FILE_PATH' do
    it 'exports the step outputs when set' do
      run_step do |result|
        expect(result[:success]).to be(true), log_of(result)
        expect(result[:outputs]).to include('AC_MOBSFSCAN_FINDING_COUNT' => '0',
                                            'AC_MOBSFSCAN_WORST_LEVEL' => 'none')
      end
    end

    it 'warns and still succeeds when missing, without exporting outputs' do
      run_step({ 'AC_ENV_FILE_PATH' => nil }) do |result|
        expect(result[:success]).to be(true), log_of(result)
        expect(result[:stdout]).to include('@@[warning] AC_ENV_FILE_PATH is not set, the step outputs are not exported.')
        expect(result[:outputs]).to be_empty
      end
    end

    it 'fails with a non-zero exit when empty' do
      run_step({ 'AC_ENV_FILE_PATH' => '' }) do |result|
        expect(result[:success]).to be false
        expect(result[:stderr]).to match(/@@\[error\] No such file or directory/)
      end
    end

    it 'fails with a non-zero exit when its directory does not exist' do
      run_step({ 'AC_ENV_FILE_PATH' => '/nonexistent/dir/env' }) do |result|
        expect(result[:success]).to be false
        expect(result[:stderr]).to include('/nonexistent/dir/env')
      end
    end
  end

  context 'PATH' do
    it 'finds python3 through PATH' do
      run_step do |result|
        expect(result[:success]).to be(true), log_of(result)
        expect(result[:stdout]).to include('@@[command] python3 -V')
      end
    end

    it 'fails naming python3 when PATH is empty' do
      run_step({ 'PATH' => '' }) do |result|
        expect(result[:success]).to be false
        expect(result[:stderr]).to include('@@[error] python3 was not found on this runner.')
        expect(result[:outputs]).to be_empty
      end
    end

    it 'fails naming python3 when PATH holds no python3' do
      Dir.mktmpdir do |empty_dir|
        run_step({ 'PATH' => empty_dir }) do |result|
          expect(result[:success]).to be false
          expect(result[:stderr]).to include('@@[error] python3 was not found on this runner.')
        end
      end
    end

    # With PATH unset, Ruby falls back to its built-in search path
    # (/usr/local/bin:/usr/bin:/bin:.), which would find the runner's real
    # python3 and install mobsfscan from the network. The child therefore gets a
    # failing input after PATH is read, so the example shows that a missing PATH
    # does not stop main.rb on its own without running any toolchain.
    it 'does not abort on a missing PATH before reaching the inputs' do
      run_step({ 'PATH' => nil, 'AC_MOBSFSCAN_SCAN_TYPE' => 'windows' }) do |result|
        expect(result[:success]).to be false
        expect(result[:stderr]).to include('@@[error] Invalid scan type `windows`')
        expect(result[:stdout]).not_to include('python3')
      end
    end
  end
end

# ─── Coverage Report ──────────────────────────────────────────────────────────
def print_coverage_report
  return unless defined?(Coverage) && Coverage.running?

  result = begin
    Coverage.result(stop: false, clear: false)
  rescue ArgumentError
    Coverage.result
  end

  data = result[MAIN_RB] || result[File.realpath(MAIN_RB)]
  return puts("\nCoverage: main.rb not found in results") unless data

  if $subprocess_coverage
    data = data.each_with_index.map do |count, i|
      count.nil? ? nil : count + $subprocess_coverage[i].to_i
    end
  end

  lines     = data.each_with_index.reject { |c, _| c.nil? }
  total     = lines.size
  covered   = lines.count { |c, _| c.to_i > 0 }
  pct       = total.positive? ? (covered * 100.0 / total).round(1) : 100.0
  uncovered = lines.select { |c, _| c.to_i == 0 }.map { |_, i| i + 1 }

  color = pct == 100 ? "\e[32;1m" : pct >= 80 ? "\e[33m" : "\e[31m"
  bar_filled = (pct / 5).round
  bar = "\e[32m" + '█' * bar_filled + "\e[90m" + '░' * (20 - bar_filled) + "\e[0m"

  puts "\n\e[90m#{'═' * 72}\e[0m"
  puts '  Coverage Report'
  puts "\e[90m#{'─' * 72}\e[0m"
  puts "  main.rb  #{bar}  #{color}#{pct}%\e[0m  (#{covered}/#{total} lines)"
  if uncovered.any? && uncovered.size <= 20
    puts "  Uncovered lines: \e[90m#{uncovered.join(', ')}\e[0m"
  elsif uncovered.any?
    puts "  Uncovered lines: \e[90m#{uncovered.first(15).join(', ')} … (+#{uncovered.size - 15} more)\e[0m"
  end
  puts "\e[90m#{'═' * 72}\e[0m"
end

# ─── Runner ───────────────────────────────────────────────────────────────────
if __FILE__ == $PROGRAM_NAME
  RSpec.configure do |config|
    config.add_formatter ReadableFormatter
    config.color  = true
    config.order  = :defined
  end

  exit_code = RSpec::Core::Runner.run(['--order', 'defined'])
  print_coverage_report
  exit exit_code
end

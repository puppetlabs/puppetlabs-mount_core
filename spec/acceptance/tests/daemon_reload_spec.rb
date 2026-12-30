require 'spec_helper_acceptance'

require 'mount_utils'

RSpec.context 'when managing mounts' do
  agents.each do |agent|
    context "on #{agent}" do
      include_context('mount context', agent)

      # Ask the agent directly, rather than guessing from the platform
      # string -- robust to any non-systemd platform (Solaris, AIX, macOS,
      # *BSD), not just the ones in today's CI matrix.
      let(:has_systemd) do
        on(agent, 'test -d /run/systemd/system', acceptable_exit_codes: [0, 1]).exit_code.zero?
      end

      let(:unit) { "#{name.tr('/', '-')}.mount" }

      # An around hook, not a skip call inside the examples below: the
      # shared 'mount context' registers its own before(:each)/after(:each)
      # (fstab backup/restore), which run regardless of what the example
      # body does. On platforms MountUtils doesn't recognize (Solaris,
      # macOS, the BSDs) those hooks call fail_test, so skipping only
      # inside the example body would still fail setup/teardown on those
      # agents. Wrapping the whole example -- including the shared
      # hooks, since example.run runs them -- means a non-systemd agent
      # never reaches any of that.
      #
      # The systemd cleanup runs after example.run (which is also after
      # the shared context's own after(:each) restores the real fstab,
      # since ordinary after hooks run in reverse registration order and
      # this one is registered last): stopping the unit and reloading
      # before that restore would reload systemd against the test's own
      # temporary fstab entries, leaving a stale generated unit behind
      # for an entry that's already been removed.
      around(:each) do |example|
        if has_systemd
          step '(setup) create mount point'
          on(agent, "mkdir /#{name}", acceptable_exit_codes: [0, 1])

          example.run

          on(agent, "systemctl stop #{unit}", acceptable_exit_codes: (0..254))
          on(agent, 'systemctl daemon-reload', acceptable_exit_codes: (0..254))
        else
          skip 'daemon_reload (PA-9015) requires systemd, which this agent does not have'
        end
      end

      # PA-9015 / PUP-9601: mount_core updates /etc/fstab and the live kernel
      # mount correctly when options change, but never tells systemd. systemd's
      # own generated .mount unit (from systemd-fstab-generator) is only
      # regenerated on boot or on an explicit 'systemctl daemon-reload', so a
      # later remount driven by systemd itself -- not by Puppet -- reverts to
      # the stale options, unless daemon_reload => true asks Puppet to keep
      # systemd's copy in sync.
      it 'reloads systemd so a later remount does not revert to stale options' do
        step 'add a noauto mount to the filesystem table with puppet, daemon_reload => true'
        args = ['ensure=present', 'fstype=tmpfs', 'device=tmpfs', 'options=noauto,size=10m', 'daemon_reload=true']
        on(agent, puppet_resource('mount', "/#{name}", args))

        step '(setup) establish a baseline mount via systemd, as if from a prior boot'
        on(agent, 'systemctl daemon-reload')
        on(agent, "systemctl start #{unit}")
        on(agent, "findmnt /#{name}") do |result|
          fail_test "expected the baseline mount #{name} to use size=10240k" unless result.stdout.include?('size=10240k')
        end

        step 'change the option with puppet, daemon_reload => true'
        args = ['ensure=present', 'fstype=tmpfs', 'device=tmpfs', 'options=noauto,size=20m', 'daemon_reload=true']
        on(agent, puppet_resource('mount', "/#{name}", args))

        step "verify systemd doesn't revert to the stale option when it re-establishes the mount on its own"
        on(agent, "systemctl stop #{unit}")
        on(agent, "systemctl start #{unit}")
        on(agent, "findmnt /#{name}") do |result|
          fail_test "mount #{name} reverted to the stale option - daemon_reload didn't keep systemd in sync" unless result.stdout.include?('size=20480k')
        end
      end

      it 'does not reload systemd when daemon_reload is left at its default (false)' do
        step 'add a noauto mount to the filesystem table with puppet, daemon_reload left at its default'
        args = ['ensure=present', 'fstype=tmpfs', 'device=tmpfs', 'options=noauto,size=10m']
        on(agent, puppet_resource('mount', "/#{name}", args))

        step '(setup) establish a baseline mount via systemd, as if from a prior boot'
        on(agent, 'systemctl daemon-reload')
        on(agent, "systemctl start #{unit}")

        step 'change the option with puppet, without ever asking for daemon_reload'
        args = ['ensure=present', 'fstype=tmpfs', 'device=tmpfs', 'options=noauto,size=20m']
        on(agent, puppet_resource('mount', "/#{name}", args))

        step 'confirm the known PA-9015 behavior still reproduces without the opt-in'
        on(agent, "systemctl stop #{unit}")
        on(agent, "systemctl start #{unit}")
        on(agent, "findmnt /#{name}") do |result|
          unless result.stdout.include?('size=10240k')
            fail_test "mount #{name} picked up size=20480k without daemon_reload => true -- this scenario " \
                      'should no longer reproduce the bug, which would mean something else started keeping systemd in sync'
          end
        end
      end
    end
  end
end

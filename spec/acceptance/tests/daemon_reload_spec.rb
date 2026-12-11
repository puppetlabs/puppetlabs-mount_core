require 'spec_helper_acceptance'

require 'mount_utils'

RSpec.context 'when managing mounts' do
  agents.each do |agent|
    context "on #{agent}" do
      include_context('mount context', agent)

      # PA-9015 / PUP-9601: mount_core updates /etc/fstab and the live kernel
      # mount correctly when options change, but never tells systemd. systemd's
      # own generated .mount unit (from systemd-fstab-generator) is only
      # regenerated on boot or on an explicit 'systemctl daemon-reload', so a
      # later remount driven by systemd itself -- not by us -- used to revert
      # to the stale options. Not applicable on AIX, which has no systemd.
      it "reloads systemd so a later remount doesn't revert to stale options" do
        skip 'systemd daemon-reload (PA-9015) is not applicable on AIX' if agent['platform'].include?('aix')

        unit = "#{name.tr('/', '-')}.mount"

        step '(setup) create mount point'
        on(agent, "mkdir /#{name}", acceptable_exit_codes: [0, 1])

        step 'add a noauto mount to the filesystem table with puppet (present)'
        args = ['ensure=present',
                'fstype=tmpfs',
                'device=tmpfs',
                'options=noauto,size=10m']
        on(agent, puppet_resource('mount', "/#{name}", args))

        step '(setup) establish a baseline mount via systemd, as if from a prior boot'
        on(agent, 'systemctl daemon-reload')
        on(agent, "systemctl start #{unit}")
        on(agent, "findmnt /#{name}") do |result|
          fail_test "expected the baseline mount #{name} to use size=10240k" unless result.stdout.include?('size=10240k')
        end

        step 'change the option with puppet, without ever calling daemon-reload ourselves'
        args = ['ensure=present',
                'fstype=tmpfs',
                'device=tmpfs',
                'options=noauto,size=20m']
        on(agent, puppet_resource('mount', "/#{name}", args))

        step "verify systemd doesn't revert to the stale option when it re-establishes the mount on its own"
        on(agent, "systemctl stop #{unit}")
        on(agent, "systemctl start #{unit}")
        on(agent, "findmnt /#{name}") do |result|
          fail_test "mount #{name} reverted to the stale option - systemd was never told to reload" unless result.stdout.include?('size=20480k')
        end
      end

      after(:each) do
        unless agent['platform'].include?('aix')
          unit = "#{name.tr('/', '-')}.mount"
          on(agent, "systemctl stop #{unit}", acceptable_exit_codes: (0..254))
          on(agent, 'systemctl daemon-reload', acceptable_exit_codes: (0..254))
        end
      end
    end
  end
end

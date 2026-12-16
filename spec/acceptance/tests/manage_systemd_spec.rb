require 'spec_helper_acceptance'

require 'mount_utils'

RSpec.context 'when managing mounts' do
  agents.each do |agent|
    context "on #{agent}" do
      include_context('mount context', agent)

      let(:source_a) { agent.tmpfile('manage-systemd-a') }
      let(:source_b) { agent.tmpfile('manage-systemd-b') }

      # Ask the agent directly, the same way the :systemd provider's own
      # 'confine exists: ...' decides suitability, rather than guessing
      # from the platform string -- robust to any non-systemd platform
      # (Solaris, AIX, macOS, *BSD), not just the ones in today's CI matrix.
      let(:has_systemd) do
        on(agent, 'test -d /run/systemd/system', acceptable_exit_codes: [0, 1]).exit_code.zero?
      end

      before(:each) do
        next unless has_systemd

        # agent.tmpfile already creates an (empty) file at that path via
        # mktemp -- remove it so the path can be reused as a directory.
        on(agent, "rm -f #{source_a} #{source_b}")
        on(agent, "mkdir -p #{source_a} #{source_b}")
        on(agent, "echo A > #{source_a}/marker")
        on(agent, "echo B > #{source_b}/marker")
      end

      after(:each) do
        on(agent, "rm -rf #{source_a} #{source_b}", acceptable_exit_codes: (0..254))
      end

      # PA-5218: 'mount -o remount' never changes a mount's source device --
      # that's a hard kernel/mount(8) limitation, not NFS-specific -- so
      # changing a bind mount's source reproduces the same symptom the
      # original NFS report did. With manage_systemd => true, the mount
      # type uses 'systemctl daemon-reload' + 'systemctl restart' on the
      # generated unit instead, which does a real unmount/remount.
      it 'picks up a changed source device on remount with manage_systemd => true (PA-5218)' do
        skip 'manage_systemd (PA-9015/PA-9014/PA-5218) requires systemd, which this agent does not have' unless has_systemd

        step '(setup) create mount point'
        on(agent, "mkdir /#{name}", acceptable_exit_codes: [0, 1])

        step 'bind-mount source_a with puppet, manage_systemd => true'
        args = ['ensure=mounted', 'fstype=none', 'options=bind', "device=#{source_a}", 'manage_systemd=true']
        on(agent, puppet_resource('mount', "/#{name}", args))
        on(agent, "cat /#{name}/marker") do |result|
          fail_test "expected the baseline bind mount #{name} to serve source_a" unless result.stdout.strip == 'A'
        end

        step 'change the device to source_b with puppet'
        args = ['ensure=mounted', 'fstype=none', 'options=bind', "device=#{source_b}", 'manage_systemd=true']
        on(agent, puppet_resource('mount', "/#{name}", args))

        step 'verify the live mount actually switched to source_b, not just /etc/fstab'
        on(agent, "cat /#{name}/marker") do |result|
          fail_test "mount #{name} is still serving source_a -- the device change was not applied live" unless result.stdout.strip == 'B'
        end
      end

      # PA-5149: changing fstype and device together (NFS -> bind mount in
      # the original report) left the old filesystem mounted underneath,
      # with 'mount -o remount' only patching the displayed flags. tmpfs ->
      # bind mount reproduces the identical shape of change.
      it 'picks up a changed fstype and device together on remount with manage_systemd => true (PA-5149)' do
        skip 'manage_systemd (PA-9015/PA-9014/PA-5218) requires systemd, which this agent does not have' unless has_systemd

        step '(setup) create mount point'
        on(agent, "mkdir /#{name}", acceptable_exit_codes: [0, 1])

        step 'mount tmpfs with puppet, manage_systemd => true'
        args = ['ensure=mounted', 'fstype=tmpfs', 'device=tmpfs', 'options=size=10m', 'manage_systemd=true']
        on(agent, puppet_resource('mount', "/#{name}", args))
        on(agent, "findmnt /#{name}") do |result|
          fail_test "expected the baseline mount #{name} to be tmpfs" unless result.stdout.include?('tmpfs')
        end

        step 'change both fstype and device to a bind mount of source_a with puppet'
        args = ['ensure=mounted', 'fstype=none', 'options=bind', "device=#{source_a}", 'manage_systemd=true']
        on(agent, puppet_resource('mount', "/#{name}", args))

        step 'verify the live mount actually became the bind mount, not still tmpfs'
        on(agent, "cat /#{name}/marker") do |result|
          fail_test "mount #{name} is still tmpfs -- the fstype/device change was not applied live" unless result.stdout.strip == 'A'
        end
      end

      # PA-9014: some options simply cannot be changed via 'mount -o
      # remount' at all -- the kernel refuses outright for e.g. tmpfs's
      # uid=/gid=, the same way it silently fails to renegotiate certain
      # NFS connection-level options. manage_systemd => true replaces the
      # remount with a real unmount/remount via systemd, which can apply
      # them.
      it 'applies an option that the kernel refuses on remount with manage_systemd => true (PA-9014)' do
        skip 'manage_systemd (PA-9015/PA-9014/PA-5218) requires systemd, which this agent does not have' unless has_systemd

        step '(setup) create mount point'
        on(agent, "mkdir /#{name}", acceptable_exit_codes: [0, 1])

        step 'mount tmpfs with uid=1000,gid=1000 and puppet, manage_systemd => true'
        args = ['ensure=mounted', 'fstype=tmpfs', 'device=tmpfs', 'options=size=5m,uid=1000,gid=1000', 'manage_systemd=true']
        on(agent, puppet_resource('mount', "/#{name}", args))
        # Capture the baseline live options rather than asserting a literal
        # uid= value: some docker hosts remap container uids (e.g. uid=1000
        # reporting as uid=100999), so the only portable check is whether
        # the options actually change, not what the raw number is.
        baseline_options = on(agent, "findmnt -no OPTIONS /#{name}").stdout.strip

        step 'change to uid=2000,gid=2000 with puppet'
        args = ['ensure=mounted', 'fstype=tmpfs', 'device=tmpfs', 'options=size=5m,uid=2000,gid=2000', 'manage_systemd=true']
        on(agent, puppet_resource('mount', "/#{name}", args))

        step 'verify the live mount options actually changed, not the stale baseline ones'
        on(agent, "findmnt -no OPTIONS /#{name}") do |result|
          if result.stdout.strip == baseline_options
            fail_test "mount #{name} still has the original options (#{baseline_options}) -- " \
                      'the kernel refused the option change via remount, and it was not re-applied'
          end
        end
      end
    end
  end
end

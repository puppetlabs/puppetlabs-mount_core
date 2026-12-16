require 'spec_helper'

describe Puppet::Type.type(:mount).provider(:systemd), unless: Puppet.features.microsoft_windows? do
  let :resource do
    Puppet::Type.type(:mount).new(name: '/mnt/pa9015', provider: described_class.name)
  end

  let :provider do
    described_class.new(resource)
  end

  it 'inherits from the parsed provider' do
    expect(described_class.ancestors).to include(Puppet::Type.type(:mount).provider(:parsed))
  end

  it 'targets /etc/fstab' do
    expect(described_class.default_target).to eq('/etc/fstab')
  end

  it 'declares the :systemd feature' do
    expect(described_class.feature?(:systemd)).to eq(true)
  end

  it 'is not suitable without /run/systemd/system' do
    allow(Puppet::FileSystem).to receive(:exist?).and_call_original
    allow(Puppet::FileSystem).to receive(:exist?).with('/run/systemd/system').and_return(false)
    expect(described_class.suitable?).to eq(false)
  end

  describe '#systemd_unit_name' do
    it 'shells out to systemd-escape to compute the unit name' do
      allow(provider).to receive(:systemd_escape).with('--path', '--suffix=mount', '/mnt/pa9015').and_return("mnt-pa9015.mount\n")
      expect(provider.systemd_unit_name).to eq('mnt-pa9015.mount')
    end
  end

  describe '#systemd_remount' do
    it 'reloads systemd and then restarts this mount\'s unit, in that order' do
      allow(provider).to receive(:systemd_unit_name).and_return('mnt-pa9015.mount')
      expect(provider).to receive(:systemctl).with('daemon-reload').ordered
      expect(provider).to receive(:systemctl).with('restart', 'mnt-pa9015.mount').ordered

      provider.systemd_remount
    end
  end

  describe '#remount' do
    context 'when manage_systemd is true' do
      let :resource do
        Puppet::Type.type(:mount).new(name: '/mnt/pa9015', provider: described_class.name, manage_systemd: true)
      end

      it 'reloads and restarts via systemd instead of the normal remount' do
        expect(provider).to receive(:systemd_remount)
        provider.remount
      end
    end

    context 'when manage_systemd is false (the default)' do
      it 'falls back to the normal mount -o remount behavior' do
        expect(provider).not_to receive(:systemd_remount)
        expect(provider).to receive(:mountcmd).with('-o', 'remount', '/mnt/pa9015')

        provider.remount
      end
    end
  end
end

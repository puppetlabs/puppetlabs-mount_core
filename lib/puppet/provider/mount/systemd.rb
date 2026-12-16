require_relative 'parsed'

Puppet::Type.type(:mount).provide(
  :systemd,
  parent: :parsed,
  default_target: '/etc/fstab',
  filetype: :flat,
) do
  @doc = "Manages filesystem mounts on systems with systemd. Identical to the
    `parsed` provider, except that when `manage_systemd => true` is set on a
    resource, changes are applied to systemd directly (`systemctl
    daemon-reload` followed by `systemctl restart` on the mount's generated
    unit) instead of the normal remount behavior. Selected automatically on
    hosts that have systemd; set `provider => parsed` to opt back out."

  confine exists: '/run/systemd/system'
  defaultfor 'kernel' => 'Linux'

  commands systemctl: 'systemctl', systemd_escape: 'systemd-escape'

  # Puppet::Util::FileParsing's record_line/text_line/@fields registration is
  # per-class state, not inherited from the parent provider the normal Ruby
  # way -- so this provider needs its own copy of the (Linux-only, since
  # that's all this provider is ever confined to) fstab format that parsed.rb
  # sets up for every platform it supports.
  @fields = [:device, :name, :fstype, :options, :dump, :pass]

  text_line :comment, match: %r{^\s*#}
  text_line :blank, match: %r{^\s*$}

  optional_fields = @fields - [:device, :name, :blockdevice]
  mandatory_fields = @fields - optional_fields
  field_pattern = '(\s*(?>\S+))'
  text_line :incomplete, match: %r{^(?!#{field_pattern}{#{mandatory_fields.length}})}

  record_line name, fields: @fields, separator: %r{\s+}, joiner: "\t", optional: optional_fields, block_eval: :instance do
    def to_line(record)
      result = record.dup
      [:device, :name].each do |param|
        if record[param].is_a?(String)
          result[param] = result[param].gsub(' ', '\\\040') if result[param].include?(' ')
        end
      end
      join(result)
    end

    def post_parse(record)
      [:device, :name].each do |param|
        if record[param].is_a?(String)
          record[param].gsub!('\040', ' ') if record[param].include?('\040')
        end
      end
      record
    end

    def pre_gen(record)
      if !record[:options] || record[:options].empty?
        record[:options] = 'defaults'
      end
      if !record[:fstype] || record[:fstype].empty?
        raise Puppet::Error, _("Mount[%{name}]: Field 'fstype' is required") % { name: record[:name] }
      end
      record
    end
  end

  # The unit name systemd's fstab generator would use for this mountpoint,
  # e.g. '/mnt/my mount' -> 'mnt-my\x20mount.mount'. Shelling out to
  # systemd-escape rather than reimplementing its escaping rules, since
  # they're nontrivial (and this module explicitly supports whitespace in
  # mountpoints on Linux).
  def systemd_unit_name
    systemd_escape('--path', '--suffix=mount', resource[:name]).chomp
  end

  def systemd_remount
    systemctl('daemon-reload')
    systemctl('restart', systemd_unit_name)
  end

  def remount
    if resource[:manage_systemd] == :true
      systemd_remount
    else
      super
    end
  end
end

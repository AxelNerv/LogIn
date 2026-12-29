"use strict";
"require form";
"require fs";
"require uci";
"require baseclass";
"require tools.widgets as widgets";
"require view.loghorizon.main as main";

const UCI_PACKAGE = main.LOGHORIZON_UCI_PACKAGE;

function isSingBoxDuration(value) {
  return /^(?=.*[1-9])([0-9]+(?:\.[0-9]+)?(?:ns|us|ms|s|m|h|d))+$/.test(value);
}

function latencyTestUrlChoices() {
  return Array.isArray(main.LATENCY_TEST_URL_OPTIONS)
    ? main.LATENCY_TEST_URL_OPTIONS
    : [main.DEFAULT_LATENCY_TEST_URL || "https://www.gstatic.com/generate_204"];
}

function validateLatencyTestUrl(value) {
  const validation = main.validateUrl(`${value || ""}`.trim());
  return validation.valid ? true : validation.message;
}

// Downloads belong on a tunnel, never on a DPI bypass section. Choosing one
// sent sing-box to fetch its rule sets over a path that is not up at startup,
// and the service then refused to start at all - with no working interface
// left to undo the setting from.
function isDownloadSectionAction(action) {
  switch (action) {
    case "connection":
    case "proxy":
    case "outbound":
    case "vpn":
      return true;
    default:
      return false;
  }
}

function refreshDownloadSectionChoices(option, capabilities) {
  const sections = option.map?.data?.state?.values?.[UCI_PACKAGE] ?? {};

  option.keylist = [];
  option.vallist = [];

  for (const secName in sections) {
    const sec = sections[secName];
    if (
      sec[".type"] === "section" &&
      sec.enabled !== "0" &&
      isDownloadSectionAction(sec.action)
    ) {
      option.value(secName, sec.label || secName);
    }
  }
}

function configureDownloadSectionOption(option, sectionOption, capabilities) {
  option.default = "";
  option.rmempty = false;
  option.cfgvalue = function (section_id) {
    return uci.get(UCI_PACKAGE, section_id, sectionOption) || "";
  };
  option.load = function (section_id) {
    refreshDownloadSectionChoices(this, capabilities);
    return this.cfgvalue(section_id);
  };
  option.write = function (section_id, value) {
    const normalized = value ? `${value}`.trim() : "";

    if (normalized) {
      uci.set(UCI_PACKAGE, section_id, sectionOption, normalized);
    } else {
      uci.unset(UCI_PACKAGE, section_id, sectionOption);
    }
  };
  option.remove = function (section_id) {
    uci.unset(UCI_PACKAGE, section_id, sectionOption);
  };
  option.validate = function (_section_id, value) {
    return value ? true : _("Select a section");
  };
}

function configureDownloadViaProxyFlag(option, sectionOption) {
  option.default = "0";
  option.rmempty = false;
  option.write = function (section_id, value) {
    const enabled = value === "1" || value === true;
    uci.set(UCI_PACKAGE, section_id, this.option, enabled ? "1" : "0");
    if (!enabled) {
      uci.unset(UCI_PACKAGE, section_id, sectionOption);
    }
  };
}

function optionListValues(option, section_id) {
  const formValue = option.formvalue(section_id);
  const value = formValue != null ? formValue : option.cfgvalue(section_id);
  return L.toArray(value)
    .map((item) => `${item || ""}`.trim())
    .filter(Boolean);
}

// ECH keys are published in the HTTPS record of the resolver's name. An
// address literal has no name to ask about, so the setting produced a main
// resolver that simply never answered, with nothing in the interface saying
// why. Refusing the combination here keeps it from ever being saved.
function dnsServerAddressLiteral(value) {
  let host = `${value || ""}`.trim();
  if (!host) {
    return "";
  }

  const scheme = host.indexOf("://");
  if (scheme >= 0) {
    host = host.slice(scheme + 3);
  }
  host = host.split("/")[0];

  if (host.startsWith("[")) {
    const end = host.indexOf("]");
    return end > 1 && main.isIPv6(host.slice(1, end)) ? host.slice(1, end) : "";
  }

  const colon = host.lastIndexOf(":");
  if (colon > 0 && !host.includes(":", colon + 1)) {
    host = host.slice(0, colon);
  }

  return main.isIPv4(host) || main.isIPv6(host) ? host : "";
}

function configureDnsList(option, choices, defaultValue) {
  Object.entries(choices).forEach(([key, label]) => {
    option.value(key, _(label));
  });
  option.default = [defaultValue];
  option.rmempty = false;
  option.validate = function (_section_id, value) {
    const normalized = `${value || ""}`.trim();
    if (!normalized) {
      return optionListValues(option, _section_id).length > 0
        ? true
        : _("Add at least one DNS server");
    }
    const validation = main.validateDNS(normalized);
    return validation.valid ? true : validation.message;
  };
}

function configureDnsFailoverVisibility(option, dnsOption, bootstrapOption) {
  option.depends("dns_server", "__loghorizon_multiple_dns__");
  option.depends("bootstrap_dns_server", "__loghorizon_multiple_dns__");
  option.retain = true;
  option.checkDepends = function (section_id) {
    return (
      optionListValues(dnsOption, section_id).length > 1 ||
      optionListValues(bootstrapOption, section_id).length > 1
    );
  };
}

function configureDnsDuration(
  option,
  defaultValue,
  dnsOption,
  bootstrapOption,
) {
  option.default = defaultValue;
  option.rmempty = false;
  option.validate = function (_section_id, value) {
    const normalized = `${value || ""}`.trim();
    if (!normalized || !isSingBoxDuration(normalized)) {
      return _("Use sing-box duration format like 10s, 1m or 2m30s");
    }
    return true;
  };
  configureDnsFailoverVisibility(option, dnsOption, bootstrapOption);
}

function createSettingsContent(section, capabilities) {
  let o = section.option(
    form.ListValue,
    "dns_type",
    _("DNS Protocol Type"),
    _("Select DNS protocol to use"),
  );
  o.value("doh", _("DNS over HTTPS (DoH)"));
  o.value("doh3", _("DNS over HTTP/3 (DoH3)"));
  o.value("doq", _("DNS over QUIC (DoQ)"));
  o.value("dot", _("DNS over TLS (DoT)"));
  o.value("udp", _("UDP (Unprotected DNS)"));
  o.default = "udp";
  o.rmempty = false;

  const dnsOption = section.option(
    form.DynamicList,
    "dns_server",
    _("DNS Servers"),
    _(
      "Main DNS server. A URL scheme may override the protocol per entry, allowing a QUIC primary and HTTPS/TLS fallback.",
    ),
  );
  configureDnsList(dnsOption, main.DNS_SERVER_OPTIONS, "77.88.8.8");

  const bootstrapOption = section.option(
    form.DynamicList,
    "bootstrap_dns_server",
    _("Bootstrap DNS Servers"),
    _(
      "DNS server used to resolve upstream DNS and proxy names. Protected presets connect to a pinned IP while verifying the resolver TLS name, so they do not need open UDP DNS.",
    ),
  );
  configureDnsList(
    bootstrapOption,
    main.BOOTSTRAP_DNS_SERVER_OPTIONS,
    "77.88.8.8",
  );

  o = section.option(
    form.Value,
    "dns_check_interval",
    _("DNS Check Interval"),
    _("How often to check the active DNS servers."),
  );
  configureDnsDuration(o, "10s", dnsOption, bootstrapOption);

  o = section.option(
    form.Value,
    "dns_recovery_check_interval",
    _("Higher-priority DNS Check"),
    _("How often to check whether a higher-priority DNS server has recovered."),
  );
  configureDnsDuration(o, "60s", dnsOption, bootstrapOption);

  o = section.option(
    form.Value,
    "dns_check_timeout",
    _("DNS Unavailability Timeout"),
    _(
      "Maximum time to wait for example.com to resolve during a DNS health check.",
    ),
  );
  configureDnsDuration(o, "2s", dnsOption, bootstrapOption);

  o = section.option(
    form.Value,
    "dns_failure_threshold",
    _("DNS failures before switching"),
    _(
      "Keep the active DNS server after an isolated failed check; switch after this many consecutive failures.",
    ),
  );
  o.default = "3";
  o.rmempty = false;
  o.datatype = "range(1,20)";
  configureDnsFailoverVisibility(o, dnsOption, bootstrapOption);

  o = section.option(
    form.Value,
    "dns_recovery_threshold",
    _("DNS successes before recovery"),
    _(
      "Return to a higher-priority DNS server only after this many consecutive successful checks.",
    ),
  );
  o.default = "3";
  o.rmempty = false;
  o.datatype = "range(1,20)";
  configureDnsFailoverVisibility(o, dnsOption, bootstrapOption);

  o = section.option(
    form.Value,
    "dns_minimum_hold_time",
    _("Minimum DNS hold time"),
    _(
      "Minimum time before returning to a higher-priority DNS server. Emergency failover is not delayed.",
    ),
  );
  configureDnsDuration(o, "60s", dnsOption, bootstrapOption);

  o = section.option(
    form.Value,
    "dns_rewrite_ttl",
    _("DNS Rewrite TTL"),
    _("Time in seconds for DNS record caching (default: 60)"),
  );
  o.default = "60";
  o.rmempty = false;
  o.validate = function (section_id, value) {
    if (!value) {
      return _("TTL value cannot be empty");
    }

    const ttl = parseInt(value);
    if (isNaN(ttl) || ttl < 0) {
      return _("TTL must be a positive number");
    }

    return true;
  };

  o = section.option(form.ListValue, "dns_strategy", _("DNS Strategy"));
  o.value("prefer_ipv4", _("Prefer IPv4"));
  o.value("ipv4_only", _("IPv4 only"));
  o.value("prefer_ipv6", _("Prefer IPv6"));
  o.value("ipv6_only", _("IPv6 only"));
  o.default = "prefer_ipv4";
  o.rmempty = false;

  o = section.option(
    form.Flag,
    "dns_ech_enabled",
    _("Encrypted Client Hello (ECH)"),
    _(
      "Hides the resolver name inside the TLS handshake, which is what providers match on when they block DoH and DoT. Requires an encrypted DNS protocol and a resolver that publishes ECH keys.",
    ),
  );
  o.depends({ dns_type: "dot" });
  o.depends({ dns_type: "doh" });
  o.depends({ dns_type: "doq" });
  o.depends({ dns_type: "doh3" });
  o.default = "0";
  o.validate = function (section_id) {
    // LuCI hands the validator the input's own value attribute, and a
    // checkbox carries value="1" whether or not it is ticked. Reading the
    // argument made this fire on every encrypted DNS type with the box
    // clear, blocking the form with nothing the user could act on.
    // formvalue asks the widget whether it is actually checked.
    if (this.formvalue(section_id) !== this.enabled) {
      return true;
    }

    const found = this.map.lookupOption("dns_server", section_id);
    const dnsOption = found && found[0] ? found[0] : null;
    if (!dnsOption) {
      return true;
    }

    const literal = optionListValues(dnsOption, section_id)
      .map(dnsServerAddressLiteral)
      .find(Boolean);

    return literal
      ? _(
          "ECH needs a DNS server given by name, but %s is an address. Use the resolver's hostname, such as dns.google.",
        ).format(literal)
      : true;
  };

  o = section.option(
    form.Flag,
    "dns_detour_enabled",
    _("DNS through proxy"),
    _(
      "Sends DNS requests through the selected connection instead of straight out. The provider then sees neither the requests nor the resolver name, so there is nothing left for it to block.",
    ),
  );
  configureDownloadViaProxyFlag(o, "dns_detour_section");

  o = section.option(
    form.ListValue,
    "dns_detour_section",
    _("DNS requests through section"),
  );
  o.depends("dns_detour_enabled", "1");
  configureDownloadSectionOption(o, "dns_detour_section", capabilities);

  o = section.option(
    widgets.DeviceSelect,
    "source_network_interfaces",
    _("Source Network Interface"),
    _("Select the network interface from which the traffic will originate"),
  );
  o.default = "br-lan";
  o.noaliases = true;
  o.nobridges = false;
  o.noinactive = false;
  o.multiple = true;
  o.filter = function (section_id, value) {
    // Block specific interface names from being selectable
    const blocked = ["wan", "phy0-ap0", "phy1-ap0", "pppoe-wan"];
    if (blocked.includes(value)) {
      return false;
    }

    // Try to find the device object by its name
    const device = this.devices.find((dev) => dev.getName() === value);

    // If no device is found, allow the value
    if (!device) {
      return true;
    }

    // Check the type of the device
    const type = device.getType();

    // Consider any Wi-Fi / wireless / wlan device as invalid
    const isWireless =
      type === "wifi" || type === "wireless" || type.includes("wlan");

    // Allow only non-wireless devices
    return !isWireless;
  };

  o = section.option(
    form.Flag,
    "enable_output_network_interface",
    _("Enable Output Network Interface"),
    _("You can select Output Network Interface, by default autodetect"),
  );
  o.default = "0";
  o.rmempty = false;

  o = section.option(
    widgets.DeviceSelect,
    "output_network_interface",
    _("Output Network Interface"),
    _("Select the network interface to which the traffic will originate"),
  );
  o.noaliases = true;
  o.multiple = false;
  o.depends("enable_output_network_interface", "1");
  o.filter = function (section_id, value) {
    // Blocked interface names that should never be selectable
    const blockedInterfaces = ["br-lan"];

    // Reject immediately if the value matches any blocked interface
    if (blockedInterfaces.includes(value)) {
      return false;
    }

    // Reject lan*
    if (value.startsWith("lan")) {
      return false;
    }

    // Reject tun*, wg*, vpn*, awg*, oc*
    if (
      value.startsWith("tun") ||
      value.startsWith("wg") ||
      value.startsWith("vpn") ||
      value.startsWith("awg") ||
      value.startsWith("oc")
    ) {
      return false;
    }

    // Try to find the device object with the given name
    const device = this.devices.find((dev) => dev.getName() === value);

    // If no device is found, allow the value
    if (!device) {
      return true;
    }

    // Get the device type (e.g., "wifi", "ethernet", etc.)
    const type = device.getType();

    // Reject wireless-related devices
    const isWireless =
      type === "wifi" || type === "wireless" || type.includes("wlan");

    return !isWireless;
  };

  o = section.option(
    form.Flag,
    "enable_badwan_interface_monitoring",
    _("Interface Monitoring"),
    _("Interface monitoring for Bad WAN"),
  );
  o.default = "0";
  o.rmempty = false;

  o = section.option(
    widgets.NetworkSelect,
    "badwan_monitored_interfaces",
    _("Monitored Interfaces"),
    _("Select the WAN interfaces to be monitored"),
  );
  o.depends("enable_badwan_interface_monitoring", "1");
  o.multiple = true;
  o.filter = function (section_id, value) {
    // Reject if the value is in the blocked list ['lan', 'loopback']
    if (["lan", "loopback"].includes(value)) {
      return false;
    }

    // Reject if the value starts with '@' (means it's an alias/reference)
    if (value.startsWith("@")) {
      return false;
    }

    // Otherwise allow it
    return true;
  };

  o = section.option(
    form.Value,
    "badwan_reload_delay",
    _("Interface Monitoring Delay"),
    _("Delay in milliseconds before reloading logIn after interface UP"),
  );
  o.depends("enable_badwan_interface_monitoring", "1");
  o.default = "2000";
  o.rmempty = false;
  o.validate = function (section_id, value) {
    if (!value) {
      return _("Delay value cannot be empty");
    }
    return true;
  };

  o = section.option(
    form.Flag,
    "enable_yacd",
    _("Enable YACD"),
    `<a href="${main.getClashUIUrl()}" target="_blank" rel="noopener noreferrer">${main.getClashUIUrl()}</a>`,
  );
  o.default = "0";
  o.rmempty = false;

  o = section.option(
    form.Flag,
    "enable_yacd_wan_access",
    _("Enable YACD WAN Access"),
    _(
      "Allows access to YACD from the WAN. Make sure to open the appropriate port in your firewall.",
    ),
  );
  o.depends("enable_yacd", "1");
  o.default = "0";
  o.rmempty = false;

  o = section.option(
    form.Value,
    "yacd_secret_key",
    _("YACD Secret Key"),
    _(
      "Secret key for authenticating remote access to YACD when WAN access is enabled.",
    ),
  );
  o.depends("enable_yacd_wan_access", "1");
  o.rmempty = false;

  o = section.option(
    form.Flag,
    "disable_quic",
    _("Disable QUIC"),
    _(
      "Disable the QUIC protocol to improve compatibility or fix issues with video streaming",
    ),
  );
  o.default = "0";
  o.rmempty = false;

  o = section.option(
    form.Flag,
    "list_update_enabled",
    _("Enable list updates"),
    _("Enable automatic updates for remote lists and rule sets"),
  );
  o.default = "1";
  o.rmempty = false;

  o = section.option(
    form.Value,
    "update_interval",
    _("List Update Frequency"),
    _("Use sing-box duration format like 1d, 12h or 30m"),
  );
  o.depends("list_update_enabled", "1");
  o.placeholder = "1d";
  o.default = "1d";
  o.rmempty = false;
  o.cfgvalue = function (section_id) {
    return uci.get(UCI_PACKAGE, section_id, "update_interval") || "1d";
  };
  o.write = function (section_id, value) {
    const normalized = value ? `${value}`.trim() : "";

    if (normalized.length) {
      uci.set(UCI_PACKAGE, section_id, "update_interval", normalized);
    } else {
      uci.set(UCI_PACKAGE, section_id, "update_interval", "1d");
    }
  };
  o.validate = function (_section_id, value) {
    const normalized = value ? `${value}`.trim() : "";

    if (!normalized.length) {
      return _("Use sing-box duration format like 1d, 12h or 30m");
    }

    if (isSingBoxDuration(normalized)) {
      return true;
    }

    return _("Use sing-box duration format like 1d, 12h or 30m");
  };

  o = section.option(
    form.Flag,
    "fakeip_reset_enabled",
    _("Clear the FakeIP cache daily"),
    _(
      "sing-box remembers which fake address it handed out for each domain, and keeps that across restarts. Once the mapping goes stale, clients are sent to an address that no longer leads anywhere and pages stop loading with nothing to explain why.",
    ),
  );
  o.default = "0";
  o.rmempty = false;

  o = section.option(
    form.ListValue,
    "fakeip_reset_hour",
    _("Hour to clear it"),
    _("The service restarts, so pick an hour when nobody is using the router."),
  );
  o.depends("fakeip_reset_enabled", "1");
  for (let hour = 0; hour < 24; hour++) {
    o.value(String(hour), `${String(hour).padStart(2, "0")}:00`);
  }
  o.default = "5";
  o.rmempty = false;

  o = section.option(
    form.Flag,
    "component_update_check_enabled",
    _("Automatic component update checks"),
    _("Automatically check installed components for new versions"),
  );
  o.default = "0";
  o.rmempty = false;

  o = section.option(
    form.Value,
    "component_update_check_interval",
    _("Component update check interval"),
    _("Use sing-box duration format like 1d, 12h or 30m"),
  );
  o.depends("component_update_check_enabled", "1");
  o.placeholder = "1d";
  o.default = "1d";
  o.rmempty = false;
  o.cfgvalue = function (section_id) {
    return (
      uci.get(UCI_PACKAGE, section_id, "component_update_check_interval") ||
      "1d"
    );
  };
  o.write = function (section_id, value) {
    const normalized = value ? `${value}`.trim() : "";
    uci.set(
      UCI_PACKAGE,
      section_id,
      "component_update_check_interval",
      normalized.length ? normalized : "1d",
    );
  };
  o.validate = function (_section_id, value) {
    const normalized = value ? `${value}`.trim() : "";

    if (normalized.length && isSingBoxDuration(normalized)) {
      return true;
    }

    return _("Use sing-box duration format like 1d, 12h or 30m");
  };

  o = section.option(
    form.Value,
    "latency_test_url",
    _("Latency test URL"),
    _(
      "Default address for checking server availability and latency. URLTest uses its own address.",
    ),
  );
  latencyTestUrlChoices().forEach((value) => o.value(value));
  o.default =
    main.DEFAULT_LATENCY_TEST_URL || "https://www.gstatic.com/generate_204";
  o.rmempty = false;
  o.validate = function (_section_id, value) {
    return validateLatencyTestUrl(value);
  };

  o = section.option(
    form.Flag,
    "download_lists_via_proxy",
    _("Download lists through a section"),
    _("Download remote lists and rule sets via the selected section"),
  );
  configureDownloadViaProxyFlag(o, "download_lists_via_proxy_section");

  o = section.option(
    form.ListValue,
    "download_lists_via_proxy_section",
    _("Download lists through"),
  );
  o.depends("download_lists_via_proxy", "1");
  configureDownloadSectionOption(
    o,
    "download_lists_via_proxy_section",
    capabilities,
  );

  o = section.option(
    form.Flag,
    "download_components_via_proxy",
    _("Download components through a section"),
    _("Download component packages via the selected section"),
  );
  configureDownloadViaProxyFlag(o, "download_components_via_proxy_section");

  o = section.option(
    form.ListValue,
    "download_components_via_proxy_section",
    _("Download components through"),
  );
  o.depends("download_components_via_proxy", "1");
  configureDownloadSectionOption(
    o,
    "download_components_via_proxy_section",
    capabilities,
  );

  o = section.option(
    form.Flag,
    "dont_touch_dhcp",
    _("Dont Touch My DHCP!"),
    _("logIn will not modify your DHCP configuration"),
  );
  o.default = "0";
  o.rmempty = false;

  o = section.option(
    form.ListValue,
    "config_path",
    _("Config File Path"),
    _(
      "Select path for sing-box config file. Change this ONLY if you know what you are doing",
    ),
  );
  o.value("/etc/sing-box/config.json", "Flash (/etc/sing-box/config.json)");
  o.value("/tmp/sing-box/config.json", "RAM (/tmp/sing-box/config.json)");
  o.default = "/etc/sing-box/config.json";
  o.rmempty = false;

  o = section.option(
    form.Value,
    "cache_path",
    _("Cache File Path"),
    _(
      "Select or enter path for sing-box cache file. Change this ONLY if you know what you are doing",
    ),
  );
  o.value("/tmp/sing-box/cache.db", "RAM (/tmp/sing-box/cache.db)");
  o.value(
    "/usr/share/sing-box/cache.db",
    "Flash (/usr/share/sing-box/cache.db)",
  );
  o.default = "/tmp/sing-box/cache.db";
  o.rmempty = false;
  o.validate = function (section_id, value) {
    if (!value) {
      return _("Cache file path cannot be empty");
    }

    if (!value.startsWith("/")) {
      return _("Path must be absolute (start with /)");
    }

    if (!value.endsWith("cache.db")) {
      return _("Path must end with cache.db");
    }

    const parts = value.split("/").filter(Boolean);
    if (parts.length < 2) {
      return _("Path must contain at least one directory (like /tmp/cache.db)");
    }

    return true;
  };

  o = section.option(
    form.ListValue,
    "log_level",
    _("Log Level"),
    _("Select the log level for sing-box"),
  );
  o.value("trace", "Trace");
  o.value("debug", "Debug");
  o.value("info", "Info");
  o.value("warn", "Warn");
  o.value("error", "Error");
  o.value("fatal", "Fatal");
  o.value("panic", "Panic");
  o.default = "warn";
  o.rmempty = false;

  o = section.option(
    form.Flag,
    "exclude_ntp",
    _("Exclude NTP"),
    _(
      "Exclude NTP protocol traffic from the tunnel to prevent it from being routed through the proxy or VPN",
    ),
  );
  o.default = "0";
  o.rmempty = false;

  o = section.option(
    form.Flag,
    "preserve_flow_offloading",
    _("Preserve Flow Offloading (fw4)"),
    _(
      "Keep OpenWrt Software and Hardware Flow Offloading enabled for direct WAN traffic by excluding logIn TProxy, FakeIP and DNS flows from fw4 flowtable",
    ),
  );
  o.default = "1";
  o.rmempty = false;

  o = section.option(
    form.Flag,
    "p2p_bypass_enabled",
    _("Bypass P2P / BitTorrent ports"),
    _(
      "Send direct WAN traffic on P2P ports straight past TProxy (even for fully routed devices) so torrents keep full speed via Flow Offloading without loading the tunnel",
    ),
  );
  o.default = "0";
  o.rmempty = false;

  o = section.option(
    form.Value,
    "p2p_bypass_ports",
    _("P2P bypass ports"),
    _(
      "Comma or space-separated ports and ranges (e.g. 6881-6889, 51413, tcp:51413, udp:6881-6889)",
    ),
  );
  o.depends("p2p_bypass_enabled", "1");
  o.placeholder = "6881-6889,51413";
  o.default = "6881-6889,51413";
  o.rmempty = false;
  o.cfgvalue = function (section_id) {
    return uci.get(UCI_PACKAGE, section_id, "p2p_bypass_ports") || "6881-6889,51413";
  };
  o.write = function (section_id, value) {
    const normalized = `${value || ""}`.trim();
    uci.set(
      UCI_PACKAGE,
      section_id,
      "p2p_bypass_ports",
      normalized || "6881-6889,51413",
    );
  };
  o.validate = function (_section_id, value) {
    const raw = `${value || ""}`.trim();
    if (!raw) {
      return true;
    }
    const tokens = raw.split(/[,;\s]+/).filter(Boolean);
    for (const token of tokens) {
      const spec = token.replace(/^(?:tcp|udp):/i, "");
      const m = spec.match(/^(\d+)(?:-(\d+))?$/);
      if (!m) {
        return _("Use ports or ranges like 6881-6889, 51413, tcp:51413, udp:6881-6889");
      }
      const start = parseInt(m[1], 10);
      const end = m[2] != null ? parseInt(m[2], 10) : start;
      if (start < 1 || start > 65535 || end < 1 || end > 65535 || start > end) {
        return _("Port numbers must be between 1 and 65535");
      }
    }
    return true;
  };

  o = section.option(
    form.Flag,
    "smart_detect_enabled",
    _("16 KB Auto-Detector (Smart Detect)"),
    _(
      "Watch direct-out TCP/TLS connections via Clash API for 10-36 KB TSPU stalls, verify direct vs proxy with a WAN canary, and route confirmed domains without restarting sing-box. UDP/games are untouched.",
    ),
  );
  o.default = "0";
  o.rmempty = false;

  o = section.option(
    form.ListValue,
    "smart_detect_mode",
    _("16 KB Auto-Detector mode"),
    _(
      "Choose whether confirmed 16 KB stalled domains are only suggested for manual review or automatically hot-reloaded into the target connection.",
    ),
  );
  o.depends("smart_detect_enabled", "1");
  o.value("suggest", _("Suggest only (manual approval)"));
  o.value("auto", _("Auto-route via proxy (hot reload)"));
  o.default = "suggest";
  o.rmempty = false;

  o = section.option(
    form.ListValue,
    "smart_detect_target",
    _("16 KB Auto-Detector target section"),
    _(
      "Connection section used to verify and route confirmed 16 KB stalled domains.",
    ),
  );
  o.depends("smart_detect_enabled", "1");
  o.default = "";
  o.rmempty = true;
  o.load = function (section_id) {
    this.keylist = [];
    this.vallist = [];
    this.value("", _("Auto (first enabled connection section)"));
    const sections = this.map?.data?.state?.values?.[UCI_PACKAGE] ?? {};
    for (const secName in sections) {
      const sec = sections[secName];
      if (
        sec &&
        sec[".type"] === "section" &&
        sec.enabled !== "0" &&
        isDownloadSectionAction(sec.action)
      ) {
        this.value(secName, sec.label || secName);
      }
    }
    return uci.get(UCI_PACKAGE, section_id, "smart_detect_target") || "";
  };
  o.write = function (section_id, value) {
    const normalized = `${value || ""}`.trim();
    if (normalized) {
      uci.set(UCI_PACKAGE, section_id, "smart_detect_target", normalized);
    } else {
      uci.unset(UCI_PACKAGE, section_id, "smart_detect_target");
    }
  };
  o.remove = function (section_id) {
    uci.unset(UCI_PACKAGE, section_id, "smart_detect_target");
  };

  o = section.option(
    form.DummyValue,
    "_smart_detect_panel",
    _("16 KB Auto-Detector management"),
  );
  o.rawhtml = true;
  o.cfgvalue = function () {
    const en = /^en/i.test(document.documentElement.lang || "");
    const tr = (ru, english) => (en ? english : ru);
    const canWrite =
      typeof L === "undefined" ||
      typeof L.hasViewPermission !== "function" ||
      !!L.hasViewPermission();

    const statusLine = E("div", { class: "lh-dpi-auto-note" }, [
      tr(
        "Нажми «Обновить статус 16 КБ», чтобы посмотреть найденные и изученные домены, или проверь домен вручную.",
        "Click Refresh 16 KB status to inspect pending suggestions and learned domains, or probe a domain manually.",
      ),
    ]);
    const listWrap = E("div", {
      style: "display:grid;gap:8px;margin-top:8px",
    });
    const probeInput = E("input", {
      type: "text",
      class: "cbi-input-text",
      placeholder: "example.com",
      style: "min-width:200px;flex:1 1 200px",
    });

    async function runCmd(args) {
      const res = await fs.exec("/usr/bin/loghorizon", args);
      const raw = `${res.stdout || ""}`.trim();
      let data = {};
      try {
        data = JSON.parse(raw.split("\n").pop() || "{}");
      } catch {
        data = {};
      }
      return { code: res.code, data };
    }

    function renderData(data) {
      const enabledLabel = data.enabled
        ? tr("Включён", "Enabled")
        : tr("Выключен", "Disabled");
      const modeLabel =
        data.mode === "auto"
          ? tr("Авто", "Auto")
          : tr("Только предложения", "Suggest");
      const targetLabel = data.target || tr("не выбрана", "none");
      const learned = Array.isArray(data.learned) ? data.learned : [];
      const suggestions = Array.isArray(data.suggestions)
        ? data.suggestions
        : [];
      statusLine.textContent =
        `${tr("Статус", "Status")}: ${enabledLabel} · ${tr("Режим", "Mode")}: ${modeLabel} · ${tr("Секция", "Target")}: ${targetLabel} · ${tr("Изучено", "Learned")}: ${learned.length} · ${tr("Предложений", "Suggestions")}: ${suggestions.length}`;

      const nodes = [];
      if (suggestions.length) {
        nodes.push(
          E("div", { class: "lh-dpi-auto-note" }, [
            E("strong", {}, [
              tr("Кандидаты (16 КБ залипание)", "Suggestions (16 KB stall)"),
            ]),
          ]),
        );
        for (const item of suggestions) {
          const dom = item.domain || item.host || "";
          if (!dom) continue;
          const rowBtns = [];
          if (canWrite) {
            rowBtns.push(
              E(
                "button",
                {
                  type: "button",
                  class: "cbi-button cbi-button-save",
                  click: async () => {
                    statusLine.textContent =
                      tr("Добавляем домен… ", "Approving domain… ") + dom;
                    await runCmd(["smart_detect_approve", dom]);
                    await loadStatus();
                  },
                },
                [tr("Одобрить", "Approve")],
              ),
            );
            rowBtns.push(
              E(
                "button",
                {
                  type: "button",
                  class: "cbi-button cbi-button-reset",
                  click: async () => {
                    await runCmd(["smart_detect_forget", dom]);
                    await loadStatus();
                  },
                },
                [tr("Скрыть", "Dismiss")],
              ),
            );
          }
          nodes.push(
            E(
              "div",
              {
                class: "lh-dpi-auto-actions",
                style: "align-items:center;justify-content:space-between",
              },
              [
                E("span", {}, [
                  dom + (item.reason ? ` (${item.reason})` : ""),
                ]),
                E("div", { class: "lh-dpi-auto-actions" }, rowBtns),
              ],
            ),
          );
        }
      }

      if (learned.length) {
        nodes.push(
          E("div", { class: "lh-dpi-auto-note" }, [
            E("strong", {}, [tr("Изученные домены", "Learned domains")]),
          ]),
        );
        for (const item of learned) {
          const dom = item.domain || "";
          if (!dom) continue;
          const rowNodes = [
            E("span", {}, [
              dom + (item.exact ? " [exact]" : ""),
            ]),
          ];
          if (canWrite) {
            rowNodes.push(
              E(
                "button",
                {
                  type: "button",
                  class: "cbi-button cbi-button-reset",
                  click: async () => {
                    statusLine.textContent =
                      tr("Удаляем домен… ", "Removing domain… ") + dom;
                    await runCmd(["smart_detect_forget", dom]);
                    await loadStatus();
                  },
                },
                [tr("Удалить", "Remove")],
              ),
            );
          }
          nodes.push(
            E(
              "div",
              {
                class: "lh-dpi-auto-actions",
                style: "align-items:center;justify-content:space-between",
              },
              rowNodes,
            ),
          );
        }
      }

      if (!nodes.length) {
        nodes.push(
          E("div", { class: "lh-dpi-auto-note" }, [
            tr(
              "Пока нет изученных доменов или активных 16 КБ кандидатов.",
              "No learned domains or pending 16 KB candidates yet.",
            ),
          ]),
        );
      }
      listWrap.replaceChildren(...nodes);
    }

    async function loadStatus() {
      refreshBtn.disabled = true;
      try {
        const { code, data } = await runCmd(["smart_detect_status"]);
        if (code !== 0 || !data || data.ok === false) {
          statusLine.textContent = tr(
            "Не удалось получить статус Smart Detect.",
            "Failed to read Smart Detect status.",
          );
          return;
        }
        renderData(data);
      } catch {
        statusLine.textContent = tr(
          "Ошибка чтения статуса Smart Detect.",
          "Smart Detect status error.",
        );
      } finally {
        refreshBtn.disabled = false;
      }
    }

    const refreshBtn = E(
      "button",
      {
        type: "button",
        class: "cbi-button cbi-button-action",
        click: () => void loadStatus(),
      },
      [tr("Обновить статус 16 КБ", "Refresh 16 KB status")],
    );

    const probeBtn = E(
      "button",
      {
        type: "button",
        class: "cbi-button cbi-button-save",
        click: async () => {
          const host = `${probeInput.value || ""}`.trim();
          if (!host) return;
          probeBtn.disabled = true;
          statusLine.textContent =
            tr("Проверяем домен на 16 КБ… ", "Probing domain for 16 KB stall… ") +
            host;
          try {
            const { data } = await runCmd(["smart_detect_probe", host]);
            statusLine.textContent =
              `${host}: ${data.state || data.error || tr("готово", "done")}` +
              (data.reason ? ` (${data.reason})` : "");
            if (data.state === "confirmed" || data.added || data.suggested) {
              await loadStatus();
            }
          } catch {
            statusLine.textContent = tr(
              "Ошибка проверки домена.",
              "Domain probe failed.",
            );
          } finally {
            probeBtn.disabled = false;
          }
        },
      },
      [tr("Проверить домен на 16 КБ", "Probe domain for 16 KB")],
    );

    const clearBtn = E(
      "button",
      {
        type: "button",
        class: "cbi-button cbi-button-remove",
        click: async () => {
          if (
            !window.confirm(
              tr(
                "Очистить все изученные домены Smart Detect?",
                "Clear all learned Smart Detect domains?",
              ),
            )
          ) {
            return;
          }
          clearBtn.disabled = true;
          try {
            await runCmd(["smart_detect_clear"]);
            await loadStatus();
          } finally {
            clearBtn.disabled = false;
          }
        },
      },
      [tr("Очистить изученные", "Clear learned")],
    );

    const actionsRow = [refreshBtn];
    if (canWrite) {
      actionsRow.push(clearBtn);
    }

    return E("div", { class: "lh-dpi-auto-box" }, [
      statusLine,
      E("div", { class: "lh-dpi-auto-actions" }, actionsRow),
      ...(canWrite
        ? [
            E(
              "div",
              { class: "lh-dpi-auto-actions", style: "align-items:center" },
              [probeInput, probeBtn],
            ),
          ]
        : []),
      listWrap,
    ]);
  };
}

const EntryPoint = {
  createSettingsContent,
};

return baseclass.extend(EntryPoint);

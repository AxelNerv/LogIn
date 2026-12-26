import { DIAGNOSTICS_CHECKS_MAP } from './contstants';
import { RemoteFakeIPMethods, LogHorizonShellMethods } from '../../../methods';
import { updateCheckStore } from './updateCheckStore';
import { getMeta } from '../helpers/getMeta';

export async function runNftCheck() {
  const { order, title, code } = DIAGNOSTICS_CHECKS_MAP.NFT;

  updateCheckStore({
    order,
    code,
    title,
    description: _('Checking, please wait'),
    state: 'loading',
    items: [],
  });

  await RemoteFakeIPMethods.getFakeIpCheck();
  await RemoteFakeIPMethods.getIpCheck();

  const nftablesChecks = await LogHorizonShellMethods.checkNftRules();

  if (!nftablesChecks.success) {
    updateCheckStore({
      order,
      code,
      title,
      description: _('Cannot receive checks result'),
      state: 'error',
      items: [],
    });

    throw new Error('Nftables checks failed');
  }

  const data = nftablesChecks.data;
  const offloadGuarded = Boolean(data.flow_offloading_guarded);
  const swOffloadWarning =
    Boolean(data.flow_offloading_enabled) && !offloadGuarded;
  const hwOffloadWarning =
    Boolean(data.flow_offloading_hw_enabled) && !offloadGuarded;

  const allGood =
    Boolean(data.table_exist) &&
    Boolean(data.rules_mangle_exist) &&
    Boolean(data.rules_mangle_counters) &&
    Boolean(data.rules_mangle_output_exist) &&
    Boolean(data.rules_mangle_output_counters) &&
    Boolean(data.rules_proxy_exist) &&
    Boolean(data.rules_proxy_counters) &&
    !data.rules_other_mark_exist &&
    !swOffloadWarning &&
    !hwOffloadWarning;

  const atLeastOneGood =
    Boolean(data.table_exist) ||
    Boolean(data.rules_mangle_exist) ||
    Boolean(data.rules_mangle_counters) ||
    Boolean(data.rules_mangle_output_exist) ||
    Boolean(data.rules_mangle_output_counters) ||
    Boolean(data.rules_proxy_exist) ||
    Boolean(data.rules_proxy_counters) ||
    !data.rules_other_mark_exist;

  const { state, description } = getMeta({ atLeastOneGood, allGood });

  const items: Array<{
    state: 'success' | 'warning' | 'error';
    key: string;
    value: string;
  }> = [
    {
      state: data.table_exist ? 'success' : 'error',
      key: _('Table exist'),
      value: '',
    },
    {
      state: data.rules_mangle_exist ? 'success' : 'error',
      key: _('Rules mangle exist'),
      value: '',
    },
    {
      state: data.rules_mangle_counters ? 'success' : 'warning',
      key: _('Rules mangle counters'),
      value: '',
    },
    {
      state: data.rules_mangle_output_exist ? 'success' : 'error',
      key: _('Rules mangle output exist'),
      value: '',
    },
    {
      state: data.rules_mangle_output_counters ? 'success' : 'error',
      key: _('Rules mangle output counters'),
      value: '',
    },
    {
      state: data.rules_proxy_exist ? 'success' : 'error',
      key: _('Rules proxy exist'),
      value: '',
    },
    {
      state: data.rules_proxy_counters ? 'success' : 'error',
      key: _('Rules proxy counters'),
      value: '',
    },
    {
      state: !data.rules_other_mark_exist ? 'success' : 'warning',
      key: !data.rules_other_mark_exist
        ? _('No other marking rules found')
        : _('Additional marking rules found'),
      value: '',
    },
    {
      state: swOffloadWarning ? 'warning' : 'success',
      key: data.flow_offloading_enabled
        ? offloadGuarded
          ? _('Software flow offloading is enabled (protected)')
          : _('Software flow offloading is enabled')
        : _('Software flow offloading is disabled'),
      value: data.flow_offloading_enabled
        ? offloadGuarded
          ? _('Direct WAN uses flowtable; logIn flows skip offloading')
          : _('Established flows may bypass packet inspection')
        : '',
    },
    {
      state: hwOffloadWarning ? 'warning' : 'success',
      key: data.flow_offloading_hw_enabled
        ? offloadGuarded
          ? _('Hardware flow offloading is enabled (protected)')
          : _('Hardware flow offloading is enabled')
        : _('Hardware flow offloading is disabled'),
      value: data.flow_offloading_hw_enabled
        ? offloadGuarded
          ? _(
              'Direct WAN uses HW offload; TProxy & NFQUEUE run outside forward',
            )
          : _('DPI traffic may bypass NFQUEUE entirely')
        : '',
    },
  ];

  if (data.p2p_bypass_enabled) {
    items.push({
      state: 'success',
      key: _('P2P / BitTorrent port bypass is enabled'),
      value: _('Direct WAN P2P traffic bypasses TProxy'),
    });
  }

  updateCheckStore({
    order,
    code,
    title,
    description,
    state,
    items,
  });

  if (!atLeastOneGood) {
    throw new Error('Nftables checks failed');
  }
}

import type { IDiagnosticsChecksStoreItem } from '../../services/store.service';
import { logger } from '../../services/logger.service';
import { DIAGNOSTICS_CHECKS } from './checks/contstants';

// Allowlist the schema. Descriptions, result items, device names, log text and
// configuration are intentionally excluded, even when masking is turned off.
export function supportReport(checks: IDiagnosticsChecksStoreItem[]) {
  const states = ['loading', 'skipped', 'success', 'error', 'warning'];
  const results = checks.flatMap(({ code, state, checkedAt }) => {
    if (
      !Object.values(DIAGNOSTICS_CHECKS).includes(code as DIAGNOSTICS_CHECKS) ||
      !states.includes(state)
    )
      return [];
    return [
      {
        code,
        state,
        checkedAt:
          typeof checkedAt === 'number' &&
          checkedAt > 0 &&
          checkedAt <= 8640000000000000
            ? new Date(checkedAt).toISOString()
            : undefined,
      },
    ];
  });
  return JSON.stringify(
    {
      format: 'logIn-support-v1',
      generatedAt: new Date().toISOString(),
      checks: results,
      events: logger.supportEvents(),
    },
    null,
    2,
  );
}

import { callBaseMethod } from './callBaseMethod';
import { ClashAPI, logIn } from '../../types';
import { executeShellCommand } from '../../../helpers';
import { isTransientRpcError } from '../../helpers/isTransientRpcError';

const SUBSCRIPTION_UPDATE_RPC_TIMEOUT_MS = 15000;
const SUBSCRIPTION_UPDATE_POLL_INTERVAL_MS = 1500;
const UI_ACTION_RPC_TIMEOUT_MS = 15000;
const UI_ACTION_TRANSIENT_RPC_GRACE_MS = 30000;
const SERVICE_ACTION_TIMEOUT_MS = 2 * 60 * 1000;
const SERVICE_ACTION_POLL_INTERVAL_MS = 1000;
const LATENCY_TEST_TIMEOUT_MS = 30 * 1000;
const LATENCY_TEST_POLL_INTERVAL_MS = 1000;
const COMPONENT_ACTION_RPC_TIMEOUT_MS = 15000;
const COMPONENT_ACTION_POLL_INTERVAL_MS = 1500;
const COMPONENT_ACTION_STATUS_REFRESH_INTERVAL_MS = 15000;
const COMPONENT_ACTION_SELF_UPDATE_SETTLE_MS = 30000;
const COMPONENT_ACTION_TRANSIENT_RPC_GRACE_MS = 30000;
const COMPONENT_ACTION_STATE_DIR = '/var/run/loghorizon/component-actions';
const GET_UI_STATE_RPC_TIMEOUT_MS = 3000;

function sleep(ms: number) {
  return new Promise<void>((resolve) => setTimeout(resolve, ms));
}

function translate(message: string) {
  return typeof _ === 'function' ? _(message) : message;
}

function parseJsonObjectOutput<T>(output: string): T | null {
  if (!output) {
    return null;
  }

  try {
    return JSON.parse(output) as T;
  } catch (_error) {
    const jsonMatch = output.match(/(\{[\s\S]*\})\s*$/);

    if (!jsonMatch) {
      return null;
    }

    try {
      return JSON.parse(jsonMatch[1]) as T;
    } catch (_jsonError) {
      return null;
    }
  }
}

function parseComponentActionOutput(output: string) {
  return parseJsonObjectOutput<logIn.ComponentActionResult>(output);
}

function parseComponentActionResult(
  response: Awaited<ReturnType<typeof executeShellCommand>>,
) {
  return parseComponentActionOutput(response.stdout);
}

function parseComponentActionStartResult(
  response: Awaited<ReturnType<typeof executeShellCommand>>,
) {
  const parsedResponse = parseComponentActionResult(response);

  if (!parsedResponse) {
    return null;
  }

  return parsedResponse as unknown as logIn.ComponentActionStartResult;
}

function parseSubscriptionUpdateStartResult(
  response: Awaited<ReturnType<typeof executeShellCommand>>,
) {
  return parseJsonObjectOutput<logIn.SubscriptionUpdateStartResult>(
    response.stdout,
  );
}

function parseSubscriptionUpdateJobState(
  response: Awaited<ReturnType<typeof executeShellCommand>>,
) {
  return parseJsonObjectOutput<logIn.SubscriptionUpdateJobState>(
    response.stdout,
  );
}

function parseUiActionStartResult(
  response: Awaited<ReturnType<typeof executeShellCommand>>,
) {
  return parseJsonObjectOutput<logIn.UiActionStartResult>(response.stdout);
}

function parseServiceActionState(
  response: Awaited<ReturnType<typeof executeShellCommand>>,
) {
  return parseJsonObjectOutput<logIn.ServiceActionState>(response.stdout);
}

function parseLatencyActionState(
  response: Awaited<ReturnType<typeof executeShellCommand>>,
) {
  return parseJsonObjectOutput<logIn.LatencyActionState>(response.stdout);
}

function isComponentActionJobId(jobId: string) {
  return /^[A-Za-z0-9._-]+$/.test(jobId) && jobId !== '.' && jobId !== '..';
}

async function readComponentActionState(jobId: string) {
  if (!isComponentActionJobId(jobId)) {
    return null;
  }

  try {
    return parseComponentActionOutput(
      await fs.read(`${COMPONENT_ACTION_STATE_DIR}/${jobId}.json`),
    );
  } catch (_error) {
    return null;
  }
}

async function readLogHorizonVersion() {
  const response = await executeShellCommand({
    command: '/usr/bin/loghorizon',
    args: ['show_version'],
    timeout: COMPONENT_ACTION_RPC_TIMEOUT_MS,
  });

  if ((response.code ?? 0) !== 0 || !response.stdout) {
    return '';
  }

  return response.stdout.trim();
}

async function isComponentActionStillRunning(
  jobId: string,
  component: logIn.ComponentName,
  action: logIn.ComponentAction,
) {
  const response = await callBaseMethod<logIn.UiState>(
    logIn.AvailableMethods.GET_UI_STATE,
    [],
    '/usr/bin/loghorizon',
    { timeout: GET_UI_STATE_RPC_TIMEOUT_MS },
  );

  return (
    response.success &&
    response.data.actions.component.some(
      (state) =>
        state.job_id === jobId &&
        state.component === component &&
        state.action === action &&
        state.running === true,
    )
  );
}

function componentActionFailure(
  response: Awaited<ReturnType<typeof executeShellCommand>>,
  parsedResponse?: Pick<logIn.ComponentActionResult, 'message'> | null,
) {
  return {
    success: false,
    error: parsedResponse?.message || response.stderr || _('Failed to execute'),
  } as logIn.MethodFailureResponse;
}

function uiActionFailure(
  response: Awaited<ReturnType<typeof executeShellCommand>>,
  parsedResponse?: { message?: string } | null,
  fallback: string = _('Failed to execute'),
) {
  return {
    success: false,
    error: parsedResponse?.message || response.stderr || fallback,
  } as logIn.MethodFailureResponse;
}

function createTransientRpcGraceTracker(graceMs: number) {
  let failureStartedAt = 0;

  return {
    reset() {
      failureStartedAt = 0;
    },
    shouldContinue(error?: string) {
      if (!isTransientRpcError(error)) {
        failureStartedAt = 0;
        return false;
      }

      if (!failureStartedAt) {
        failureStartedAt = Date.now();
      }

      return Date.now() - failureStartedAt < graceMs;
    },
  };
}

export const LogHorizonShellMethods = {
  checkDNSAvailable: async () =>
    callBaseMethod<logIn.DnsCheckResult>(
      logIn.AvailableMethods.CHECK_DNS_AVAILABLE,
    ),
  checkConnectivityPath: async () =>
    callBaseMethod<logIn.ConnectivityPathCheckResult>(
      logIn.AvailableMethods.CHECK_CONNECTIVITY_PATH,
      [],
      '/usr/bin/loghorizon',
      { timeout: 30000 },
    ),
  checkFakeIP: async () =>
    callBaseMethod<logIn.FakeIPCheckResult>(
      logIn.AvailableMethods.CHECK_FAKEIP,
    ),
  checkNftRules: async () =>
    callBaseMethod<logIn.NftRulesCheckResult>(
      logIn.AvailableMethods.CHECK_NFT_RULES,
    ),
  checkZapretRuntime: async () =>
    callBaseMethod<logIn.ZapretCheckResult>(
      logIn.AvailableMethods.CHECK_ZAPRET_RUNTIME,
    ),
  checkZapret2Runtime: async () =>
    callBaseMethod<logIn.Zapret2CheckResult>(
      logIn.AvailableMethods.CHECK_ZAPRET2_RUNTIME,
    ),
  checkByedpiRuntime: async () =>
    callBaseMethod<logIn.ByedpiCheckResult>(
      logIn.AvailableMethods.CHECK_BYEDPI_RUNTIME,
    ),
  checkInboundsConfig: async () =>
    callBaseMethod<logIn.InboundsConfigCheckResult>(
      logIn.AvailableMethods.CHECK_INBOUNDS_CONFIG,
    ),
  getStatus: async () =>
    callBaseMethod<logIn.GetStatus>(logIn.AvailableMethods.GET_STATUS),
  getOutboundMetadata: async (section: string) =>
    callBaseMethod<logIn.GetOutboundMetadata>(
      logIn.AvailableMethods.GET_OUTBOUND_METADATA,
      [section],
    ),
  getSubscriptionMetadata: async (section: string) =>
    callBaseMethod<logIn.SubscriptionMetadata | logIn.SubscriptionMetadata[]>(
      logIn.AvailableMethods.GET_SUBSCRIPTION_METADATA,
      [section],
    ),
  checkSingBox: async () =>
    callBaseMethod<logIn.SingBoxCheckResult>(
      logIn.AvailableMethods.CHECK_SING_BOX,
    ),
  checkInbounds: async () =>
    callBaseMethod<logIn.InboundsCheckResult>(
      logIn.AvailableMethods.CHECK_INBOUNDS,
    ),
  getSingBoxStatus: async () =>
    callBaseMethod<logIn.GetSingBoxStatus>(
      logIn.AvailableMethods.GET_SING_BOX_STATUS,
    ),
  getZapretStatus: async () =>
    callBaseMethod<logIn.GetZapretStatus>(
      logIn.AvailableMethods.GET_ZAPRET_STATUS,
    ),
  getZapret2Status: async () =>
    callBaseMethod<logIn.GetZapret2Status>(
      logIn.AvailableMethods.GET_ZAPRET2_STATUS,
    ),
  getByedpiStatus: async () =>
    callBaseMethod<logIn.GetByedpiStatus>(
      logIn.AvailableMethods.GET_BYEDPI_STATUS,
    ),
  getClashApiProxies: async () =>
    callBaseMethod<ClashAPI.Proxies>(logIn.AvailableMethods.CLASH_API, [
      logIn.AvailableClashAPIMethods.GET_PROXIES,
    ]),
  getClashApiConnections: async () =>
    callBaseMethod<unknown>(logIn.AvailableMethods.CLASH_API, [
      logIn.AvailableClashAPIMethods.GET_CONNECTIONS,
    ]),
  getClashApiProxyLatency: async (tag: string, timeout = '5000') =>
    callBaseMethod<logIn.GetClashApiProxyLatency>(
      logIn.AvailableMethods.CLASH_API,
      [logIn.AvailableClashAPIMethods.GET_PROXY_LATENCY, tag, timeout],
    ),
  getClashApiProxyLatencies: async (tags: string[]) =>
    callBaseMethod<logIn.GetClashApiProxyLatencies>(
      logIn.AvailableMethods.CLASH_API,
      [
        logIn.AvailableClashAPIMethods.GET_PROXY_LATENCIES,
        JSON.stringify(tags),
        '5000',
      ],
    ),
  getClashApiGroupLatency: async (tag: string) =>
    callBaseMethod<logIn.GetClashApiGroupLatency>(
      logIn.AvailableMethods.CLASH_API,
      [logIn.AvailableClashAPIMethods.GET_GROUP_LATENCY, tag, '10000'],
    ),
  setClashApiGroupProxy: async (group: string, proxy: string) =>
    callBaseMethod<unknown>(logIn.AvailableMethods.CLASH_API, [
      logIn.AvailableClashAPIMethods.SET_GROUP_PROXY,
      group,
      proxy,
    ]),
  selectSectionOutbound: async (section: string, proxy: string) => {
    const response = await executeShellCommand({
      command: '/usr/bin/loghorizon',
      args: [logIn.AvailableMethods.SELECT_SECTION_OUTBOUND, section, proxy],
      timeout: UI_ACTION_RPC_TIMEOUT_MS,
    });
    const parsed = parseJsonObjectOutput<{
      ok?: boolean;
      section?: string;
      selector?: string;
      selected?: string;
      unhidden?: boolean;
      error?: string;
    }>(response.stdout);

    if ((response.code ?? 0) !== 0 || !parsed?.ok) {
      return {
        success: false,
        error: parsed?.error || response.stderr || _('Failed to switch proxy'),
      } as logIn.MethodFailureResponse;
    }

    return {
      success: true,
      data: parsed,
    } as logIn.MethodSuccessResponse<typeof parsed>;
  },
  closeClashApiConnection: async (connectionId: string) =>
    callBaseMethod<unknown>(logIn.AvailableMethods.CLASH_API, [
      logIn.AvailableClashAPIMethods.CLOSE_CONNECTION,
      connectionId,
    ]),
  closeAllClashApiConnections: async () =>
    callBaseMethod<unknown>(logIn.AvailableMethods.CLASH_API, [
      logIn.AvailableClashAPIMethods.CLOSE_ALL_CONNECTIONS,
    ]),
  enable: async () =>
    callBaseMethod<unknown>(
      logIn.AvailableMethods.ENABLE,
      [],
      '/etc/init.d/loghorizon',
      { allowEmptyStdout: true, expectText: true },
    ),
  disable: async () =>
    callBaseMethod<unknown>(
      logIn.AvailableMethods.DISABLE,
      [],
      '/etc/init.d/loghorizon',
      { allowEmptyStdout: true, expectText: true },
    ),
  globalCheck: async (masked = true) =>
    callBaseMethod<unknown>(
      logIn.AvailableMethods.GLOBAL_CHECK,
      [masked ? 'masked' : 'raw'],
      '/usr/bin/loghorizon',
      { expectText: true },
    ),
  showSingBoxConfig: async (masked = true) =>
    callBaseMethod<unknown>(logIn.AvailableMethods.SHOW_SING_BOX_CONFIG, [
      masked ? 'masked' : 'raw',
    ]),
  checkLogs: async () =>
    callBaseMethod<unknown>(
      logIn.AvailableMethods.CHECK_LOGS,
      [],
      '/usr/bin/loghorizon',
      { expectText: true },
    ),
  checkSingBoxLogs: async () =>
    callBaseMethod<unknown>(
      logIn.AvailableMethods.CHECK_SING_BOX_LOGS,
      [],
      '/usr/bin/loghorizon',
      { expectText: true },
    ),
  getSystemInfo: async () =>
    callBaseMethod<logIn.GetSystemInfo>(logIn.AvailableMethods.GET_SYSTEM_INFO),
  getServerCapabilities: async () =>
    callBaseMethod<logIn.GetServerCapabilities>(
      logIn.AvailableMethods.GET_SERVER_CAPABILITIES,
    ),
  getUiCapabilities: async () =>
    callBaseMethod<logIn.GetUiCapabilities>(
      logIn.AvailableMethods.GET_UI_CAPABILITIES,
    ),
  getUiState: async () =>
    callBaseMethod<logIn.UiState>(
      logIn.AvailableMethods.GET_UI_STATE,
      [],
      '/usr/bin/loghorizon',
      { timeout: GET_UI_STATE_RPC_TIMEOUT_MS },
    ),
  serviceActionStart: async (action: logIn.ServiceAction) => {
    const response = await executeShellCommand({
      command: '/usr/bin/loghorizon',
      args: [logIn.AvailableMethods.SERVICE_ACTION_ASYNC, action],
      timeout: UI_ACTION_RPC_TIMEOUT_MS,
    });
    const parsedResponse = parseUiActionStartResult(response);

    if (
      (response.code ?? 0) !== 0 ||
      !parsedResponse?.success ||
      !parsedResponse.job_id
    ) {
      return uiActionFailure(
        response,
        parsedResponse,
        _('Service action failed'),
      );
    }

    return {
      success: true,
      data: parsedResponse,
    } as logIn.MethodSuccessResponse<logIn.UiActionStartResult>;
  },
  serviceActionStatus: async (jobId: string) => {
    const response = await executeShellCommand({
      command: '/usr/bin/loghorizon',
      args: [logIn.AvailableMethods.SERVICE_ACTION_STATUS, jobId],
      timeout: UI_ACTION_RPC_TIMEOUT_MS,
    });
    const parsedResponse = parseServiceActionState(response);

    if ((response.code ?? 0) !== 0 || !parsedResponse) {
      return uiActionFailure(
        response,
        parsedResponse,
        _('Service action failed'),
      );
    }

    return {
      success: true,
      data: parsedResponse,
    } as logIn.MethodSuccessResponse<logIn.ServiceActionState>;
  },
  waitServiceActionJob: async (jobId: string, startedAt = Date.now()) => {
    while (Date.now() - startedAt < SERVICE_ACTION_TIMEOUT_MS) {
      await sleep(SERVICE_ACTION_POLL_INTERVAL_MS);

      const response = await LogHorizonShellMethods.serviceActionStatus(jobId);

      if (!response.success) {
        return response;
      }

      if (response.data.running) {
        continue;
      }

      return response;
    }

    return {
      success: false,
      error: _('Operation timed out'),
    } as logIn.MethodFailureResponse;
  },
  latencyTestStart: async (
    latencyType: logIn.LatencyActionState['latency_type'],
    section: string,
    tag: string,
    timeout?: string,
  ) => {
    const response = await executeShellCommand({
      command: '/usr/bin/loghorizon',
      args: [
        logIn.AvailableMethods.LATENCY_TEST_ASYNC,
        latencyType,
        section,
        tag,
        ...(timeout ? [timeout] : []),
      ],
      timeout: UI_ACTION_RPC_TIMEOUT_MS,
    });
    const parsedResponse = parseUiActionStartResult(response);

    if (
      (response.code ?? 0) !== 0 ||
      !parsedResponse?.success ||
      !parsedResponse.job_id
    ) {
      return uiActionFailure(
        response,
        parsedResponse,
        _('Latency test failed'),
      );
    }

    return {
      success: true,
      data: parsedResponse,
    } as logIn.MethodSuccessResponse<logIn.UiActionStartResult>;
  },
  latencyTestStatus: async (jobId: string) => {
    const response = await executeShellCommand({
      command: '/usr/bin/loghorizon',
      args: [logIn.AvailableMethods.LATENCY_TEST_STATUS, jobId],
      timeout: UI_ACTION_RPC_TIMEOUT_MS,
    });
    const parsedResponse = parseLatencyActionState(response);

    if ((response.code ?? 0) !== 0 || !parsedResponse) {
      return uiActionFailure(
        response,
        parsedResponse,
        _('Latency test failed'),
      );
    }

    return {
      success: true,
      data: parsedResponse,
    } as logIn.MethodSuccessResponse<logIn.LatencyActionState>;
  },
  waitLatencyTestJob: async (jobId: string, startedAt = Date.now()) => {
    const transientRpc = createTransientRpcGraceTracker(
      UI_ACTION_TRANSIENT_RPC_GRACE_MS,
    );

    while (Date.now() - startedAt < LATENCY_TEST_TIMEOUT_MS) {
      await sleep(LATENCY_TEST_POLL_INTERVAL_MS);

      const response = await LogHorizonShellMethods.latencyTestStatus(jobId);

      if (!response.success) {
        if (transientRpc.shouldContinue(response.error)) {
          continue;
        }

        return response;
      }

      transientRpc.reset();
      if (response.data.running) {
        continue;
      }

      return response;
    }

    return {
      success: false,
      error: _('Operation timed out'),
    } as logIn.MethodFailureResponse;
  },
  uiActionAck: async (
    kind: 'service' | 'latency' | 'component' | 'subscription',
    jobId: string,
  ) => {
    const response = await executeShellCommand({
      command: '/usr/bin/loghorizon',
      args: [logIn.AvailableMethods.UI_ACTION_ACK, kind, jobId],
      timeout: UI_ACTION_RPC_TIMEOUT_MS,
    });
    const parsedResponse = parseUiActionStartResult(response);

    if ((response.code ?? 0) !== 0 || !parsedResponse?.success) {
      return uiActionFailure(response, parsedResponse);
    }

    return {
      success: true,
      data: parsedResponse,
    } as logIn.MethodSuccessResponse<logIn.UiActionStartResult>;
  },
  componentActionStart: async (
    component: logIn.ComponentName,
    action: logIn.ComponentAction,
    targetVersion?: string,
  ) => {
    const trimmedTarget = (targetVersion || '').trim();
    const args = trimmedTarget
      ? [
          logIn.AvailableMethods.COMPONENT_INSTALL_VERSION_ASYNC,
          component,
          action,
          trimmedTarget,
        ]
      : [logIn.AvailableMethods.COMPONENT_ACTION_ASYNC, component, action];
    const response = await executeShellCommand({
      command: '/usr/bin/loghorizon',
      args,
      timeout: COMPONENT_ACTION_RPC_TIMEOUT_MS,
    });
    const parsedResponse = parseComponentActionStartResult(response);

    if (
      (response.code ?? 0) !== 0 ||
      !parsedResponse?.success ||
      !parsedResponse.job_id
    ) {
      return componentActionFailure(response, parsedResponse);
    }

    return {
      success: true,
      data: parsedResponse,
    } as logIn.MethodSuccessResponse<logIn.ComponentActionStartResult>;
  },
  componentVersions: async (
    component: logIn.ComponentName,
    option?: string,
  ) => {
    const args = option
      ? [logIn.AvailableMethods.COMPONENT_VERSIONS, component, option]
      : [logIn.AvailableMethods.COMPONENT_VERSIONS, component];
    const response = await executeShellCommand({
      command: '/usr/bin/loghorizon',
      args,
      timeout: 25000,
    });
    const parsedResponse = parseJsonObjectOutput<logIn.ComponentVersionsResult>(
      response.stdout,
    );

    if (!parsedResponse) {
      return {
        success: false,
        error: response.stderr || _('Failed to load versions'),
      } as logIn.MethodFailureResponse;
    }

    if ((response.code ?? 0) !== 0 && !parsedResponse.success) {
      return {
        success: false,
        error:
          parsedResponse.message ||
          response.stderr ||
          _('Failed to load versions'),
      } as logIn.MethodFailureResponse;
    }

    return {
      success: true,
      data: parsedResponse,
    } as logIn.MethodSuccessResponse<logIn.ComponentVersionsResult>;
  },
  componentActionStatus: async (jobId: string) => {
    const response = await executeShellCommand({
      command: '/usr/bin/loghorizon',
      args: [logIn.AvailableMethods.COMPONENT_ACTION_STATUS, jobId],
      timeout: COMPONENT_ACTION_RPC_TIMEOUT_MS,
    });
    const parsedResponse = parseComponentActionResult(response);

    if ((response.code ?? 0) !== 0 || !parsedResponse) {
      return componentActionFailure(response, parsedResponse);
    }

    return {
      success: true,
      data: parsedResponse,
    } as logIn.MethodSuccessResponse<logIn.ComponentActionResult>;
  },
  componentUpdateCheckCache: async () =>
    callBaseMethod<logIn.ComponentUpdateCheckCache>(
      logIn.AvailableMethods.COMPONENT_UPDATE_CHECK_CACHE,
    ),
  waitComponentActionJob: async (
    jobId: string,
    component: logIn.ComponentName,
    action: logIn.ComponentAction,
    expectedLatestVersion?: string,
  ) => {
    const selfUpdateDeadline = Date.now() + 300_000;
    let selfUpdateVersionMatchedAt = 0;
    let selfUpdateConsecutiveFailures = 0;
    let lastStatusRefreshAt = 0;
    const transientRpc = createTransientRpcGraceTracker(
      COMPONENT_ACTION_TRANSIENT_RPC_GRACE_MS,
    );

    while (true) {
      await sleep(COMPONENT_ACTION_POLL_INTERVAL_MS);

      const stateResponse = await readComponentActionState(jobId);

      if (stateResponse) {
        if (!stateResponse.running) {
          transientRpc.reset();
          return {
            success: true,
            data: stateResponse,
          } as logIn.MethodSuccessResponse<logIn.ComponentActionResult>;
        }

        if (
          Date.now() - lastStatusRefreshAt <
          COMPONENT_ACTION_STATUS_REFRESH_INTERVAL_MS
        ) {
          continue;
        }
      }

      lastStatusRefreshAt = Date.now();
      const statusResponse = await executeShellCommand({
        command: '/usr/bin/loghorizon',
        args: [logIn.AvailableMethods.COMPONENT_ACTION_STATUS, jobId],
        timeout: COMPONENT_ACTION_RPC_TIMEOUT_MS,
      });
      const parsedResponse = parseComponentActionResult(statusResponse);

      if ((statusResponse.code ?? 0) !== 0 || !parsedResponse) {
        if (stateResponse?.running) {
          transientRpc.reset();
          continue;
        }

        if (await isComponentActionStillRunning(jobId, component, action)) {
          transientRpc.reset();
          continue;
        }

        const failure = componentActionFailure(statusResponse, parsedResponse);

        if (transientRpc.shouldContinue(failure.error)) {
          continue;
        }

        if (component === 'loghorizon' && action === 'install') {
          selfUpdateConsecutiveFailures += 1;
          const installedVersion = expectedLatestVersion
            ? await readLogHorizonVersion()
            : '';

          if (
            expectedLatestVersion &&
            installedVersion === expectedLatestVersion
          ) {
            if (!selfUpdateVersionMatchedAt) {
              selfUpdateVersionMatchedAt = Date.now();
            }

            if (
              Date.now() - selfUpdateVersionMatchedAt >=
              COMPONENT_ACTION_SELF_UPDATE_SETTLE_MS
            ) {
              return {
                success: true,
                data: {
                  success: true,
                  component,
                  action,
                  message: translate('logIn has been installed'),
                  current_version: installedVersion,
                  latest_version: expectedLatestVersion,
                  changed: true,
                  status: 'latest',
                },
              } as logIn.MethodSuccessResponse<logIn.ComponentActionResult>;
            }
          }

          if (
            Date.now() >= selfUpdateDeadline ||
            selfUpdateConsecutiveFailures >= 60
          ) {
            return failure;
          }

          continue;
        }

        return failure;
      }

      transientRpc.reset();
      selfUpdateConsecutiveFailures = 0;
      if (parsedResponse.running) {
        continue;
      }

      return {
        success: true,
        data: parsedResponse,
      } as logIn.MethodSuccessResponse<logIn.ComponentActionResult>;
    }
  },
  subscriptionUpdateStart: async (section?: string, sourceIndex?: number) => {
    const startArgs = [
      logIn.AvailableMethods.SUBSCRIPTION_UPDATE_ASYNC,
      ...(section ? [section] : []),
      ...(section && sourceIndex !== undefined ? [String(sourceIndex)] : []),
    ];
    const response = await executeShellCommand({
      command: '/usr/bin/loghorizon',
      args: startArgs,
      timeout: SUBSCRIPTION_UPDATE_RPC_TIMEOUT_MS,
    });
    const parsedResponse = parseSubscriptionUpdateStartResult(response);

    if (
      (response.code ?? 0) !== 0 ||
      !parsedResponse?.success ||
      !parsedResponse.job_id
    ) {
      return {
        success: false,
        error:
          parsedResponse?.message ||
          response.stderr ||
          _('Subscription update failed'),
      } as logIn.MethodFailureResponse;
    }

    return {
      success: true,
      data: parsedResponse,
    } as logIn.MethodSuccessResponse<logIn.SubscriptionUpdateStartResult>;
  },
  subscriptionUpdateStatus: async (jobId: string) => {
    const response = await executeShellCommand({
      command: '/usr/bin/loghorizon',
      args: [logIn.AvailableMethods.SUBSCRIPTION_UPDATE_STATUS, jobId],
      timeout: SUBSCRIPTION_UPDATE_RPC_TIMEOUT_MS,
    });
    const parsedResponse = parseSubscriptionUpdateJobState(response);

    if ((response.code ?? 0) !== 0 || !parsedResponse) {
      return {
        success: false,
        error: response.stderr || _('Subscription update failed'),
      } as logIn.MethodFailureResponse;
    }

    return {
      success: true,
      data: parsedResponse,
    } as logIn.MethodSuccessResponse<logIn.SubscriptionUpdateJobState>;
  },
  waitSubscriptionUpdateJob: async (jobId: string) => {
    const transientRpc = createTransientRpcGraceTracker(
      UI_ACTION_TRANSIENT_RPC_GRACE_MS,
    );

    while (true) {
      await sleep(SUBSCRIPTION_UPDATE_POLL_INTERVAL_MS);

      const response =
        await LogHorizonShellMethods.subscriptionUpdateStatus(jobId);

      if (!response.success) {
        if (transientRpc.shouldContinue(response.error)) {
          continue;
        }

        return response;
      }

      transientRpc.reset();
      if (response.data.running) {
        continue;
      }

      return response;
    }
  },
};

import { onMount, preserveScrollForPage } from '../../../helpers';
import { LOGHORIZON_ACTION_PROVIDERS_AVAILABILITY_EVENT } from '../../../constants';
import { normalizeCompiledVersion } from '../../../helpers/normalizeCompiledVersion';
import { showToast } from '../../../helpers/showToast';
import {
  renderDownloadIcon24,
  renderRotateCcwIcon24,
  renderSearchIcon24,
  renderSquareChartGanttIcon24,
  renderXIcon24,
} from '../../../icons';
import { renderButton } from '../../../partials';
import { getComponentActionKey } from '../../helpers/getComponentActionKey';
import type { UpdatesActionKey } from '../../helpers/getComponentActionKey';
import { isTransientRpcError } from '../../helpers/isTransientRpcError';
import { isActiveLuciTab } from '../../helpers/isActiveLuciTab';
import { shouldShowLoadingForRestoredAction } from '../../helpers/restoredActionLoading';
import {
  formatSingBoxVersion,
  normalizeSingBoxVariantFields,
} from '../../helpers/singBoxVariant';
import {
  hasLocalMutatingServiceActionLoading,
  isServiceTransitionStatus,
} from '../diagnostic/serviceTransition';
import { shouldApplyCompletedComponentActionResult } from './componentActionCompletion';
import {
  shouldPreserveCompletedCheckResultOnNextMount,
  shouldExposeCheckResults,
  shouldRefreshComponentStateBeforeRender,
  shouldResetCheckResultsOnMount,
} from './checkResultLifecycle';
import { LogHorizonShellMethods } from '../../methods';
import {
  logger,
  markUiActionOwned,
  setLocalComponentAction,
  shouldNotifyOwnedUiAction,
  store,
  StoreType,
} from '../../services';
import { ensureSystemInfo } from '../../services/systemInfo.service';
import {
  getCachedRuntimeUiState,
  refreshRuntimeUiState,
  subscribeRuntimeUiState,
} from '../../services/runtimeUiState.service';
import { logIn } from '../../types';

type UpdateStatus = StoreType['updatesChecks'][logIn.ComponentName]['status'];

interface ComponentActionButton {
  key: UpdatesActionKey;
  text: string;
  icon: () => SVGSVGElement;
  component: logIn.ComponentName;
  action: logIn.ComponentAction;
  targetVersion?: string;
}

interface VersionPickerState {
  open: boolean;
  loading: boolean;
  loaded: boolean;
  requestSeq: number;
  variant: string;
  versions: logIn.ComponentVersionItem[];
  selectedTag: string;
  cached: boolean;
  rateLimited: boolean;
  source: string;
  message: string;
  error: string;
}

function createEmptyVersionPickerState(): VersionPickerState {
  return {
    open: false,
    loading: false,
    loaded: false,
    requestSeq: 0,
    variant: '',
    versions: [],
    selectedTag: '',
    cached: false,
    rateLimited: false,
    source: '',
    message: '',
    error: '',
  };
}

function safeGitHubReleaseUrl(url?: string): string {
  const value = (url || '').trim();
  if (!/^https:\/\/github\.com\/[^\s"'<>]+$/i.test(value)) {
    return '';
  }
  return value;
}

function isUpdatesViewWritable(): boolean {
  const luci = (globalThis as { L?: { hasViewPermission?: () => boolean } }).L;
  if (!luci || typeof luci.hasViewPermission !== 'function') {
    return true;
  }
  return Boolean(luci.hasViewPermission());
}

const versionPickers: Record<logIn.ComponentName, VersionPickerState> = {
  loghorizon: createEmptyVersionPickerState(),
  sing_box: createEmptyVersionPickerState(),
  zapret: createEmptyVersionPickerState(),
  zapret2: createEmptyVersionPickerState(),
  byedpi: createEmptyVersionPickerState(),
};

interface ComponentCard {
  component: logIn.ComponentName;
  column: 0 | 1;
  title: string;
  version: string;
  latestVersion?: string;
  releaseUrl?: string;
  actions: ComponentActionButton[];
}

let updatesLifecycleRegistered = false;
let updatesControllerInitialized = false;
let updatesMounted = false;
let updatesMountId = 0;
let pageUnloading = false;
let preserveCheckResultsOnNextMount = false;
let componentUpdateCheckCacheResolved = false;
let componentUpdateCheckCacheSnapshot: logIn.ComponentUpdateCheckCache | null =
  null;
let componentUpdateCheckCachePromise: Promise<logIn.ComponentUpdateCheckCache> | null =
  null;
let componentActionStateUnsubscribe: (() => void) | null = null;
let componentActionStateRefreshPromise: Promise<void> | null = null;
const followedComponentJobs = new Set<string>();
const handledComponentJobs = new Set<string>();

if (typeof window !== 'undefined') {
  window.addEventListener('pagehide', () => {
    pageUnloading = true;
  });
  window.addEventListener('pageshow', () => {
    pageUnloading = false;
  });
}

function isNotInstalled(version: string | undefined) {
  return !version || version === 'not installed';
}

function shouldShowInstallAfterCheck(component: logIn.ComponentName) {
  const status = getVisibleCheckResult(component)?.status;

  return status === 'outdated' || status === 'dev';
}

function getVisibleCheckResult(component: logIn.ComponentName) {
  if (
    !shouldExposeCheckResults({
      mounted: updatesMounted,
      cacheResolved: componentUpdateCheckCacheResolved,
    })
  ) {
    return null;
  }

  return store.get().updatesChecks[component];
}

function getLatestVersion(component: logIn.ComponentName) {
  const checkResult = getVisibleCheckResult(component);

  if (!checkResult || !shouldShowInstallAfterCheck(component)) {
    return undefined;
  }

  return checkResult.latest_version || undefined;
}

function getGitHubReleaseUrl(component: logIn.ComponentName) {
  const checkResult = getVisibleCheckResult(component);

  if (
    !checkResult ||
    !shouldShowInstallAfterCheck(component) ||
    !checkResult.release_url
  ) {
    return undefined;
  }

  return checkResult.release_url;
}

function isAnyActionLoading() {
  return Object.values(store.get().updatesActions).some((item) => item.loading);
}

function isServiceRuntimeActionLoading() {
  const state = store.get();

  return (
    hasLocalMutatingServiceActionLoading(state.diagnosticsActions) ||
    isServiceTransitionStatus(state.servicesInfoWidget.data.loghorizonStatus)
  );
}

function isSystemInfoLoading() {
  const systemInfo = store.get().diagnosticsSystemInfo;

  return systemInfo.loading || !systemInfo.loaded;
}

function setActionLoading(
  action: UpdatesActionKey,
  loading: boolean,
  local = false,
) {
  if (local || !loading) {
    setLocalComponentAction(action, loading && local);
  }

  const updatesActions = store.get().updatesActions;

  store.set({
    updatesActions: {
      ...updatesActions,
      [action]: { loading },
    },
  });
}

function beginComponentAction(button: ComponentActionButton) {
  if (isAnyActionLoading()) {
    return false;
  }

  setActionLoading(button.key, true, true);
  return true;
}

function setCheckResult(
  component: logIn.ComponentName,
  status: UpdateStatus,
  latestVersion: string,
  releaseUrl: string = '',
) {
  const updatesChecks = store.get().updatesChecks;

  store.set({
    updatesChecks: {
      ...updatesChecks,
      [component]: {
        status,
        latest_version: latestVersion,
        release_url: releaseUrl,
      },
    },
  });
}

function resetCheckResult(component: logIn.ComponentName) {
  setCheckResult(component, null, '');
}

function applyCachedCheckResults(results: logIn.ComponentActionResult[]) {
  results.forEach((result) => {
    const status = result.status || null;

    if (status === 'latest' || status === 'outdated' || status === 'dev') {
      setCheckResult(
        result.component,
        status,
        result.latest_version || '',
        result.release_url || '',
      );
    }
  });
}

function loadComponentUpdateCheckCache({ force = false } = {}) {
  if (!force && componentUpdateCheckCacheSnapshot) {
    return Promise.resolve(componentUpdateCheckCacheSnapshot);
  }

  if (componentUpdateCheckCachePromise) {
    return componentUpdateCheckCachePromise;
  }

  const promise = LogHorizonShellMethods.componentUpdateCheckCache()
    .then((response) =>
      response.success
        ? response.data
        : ({
            enabled: false,
            results: [],
          } satisfies logIn.ComponentUpdateCheckCache),
    )
    .then((cache) => {
      componentUpdateCheckCacheSnapshot = cache;
      return cache;
    })
    .finally(() => {
      if (componentUpdateCheckCachePromise === promise) {
        componentUpdateCheckCachePromise = null;
      }
    });

  componentUpdateCheckCachePromise = promise;
  return promise;
}

function getErrorMessage(error: unknown, fallback: string) {
  return error instanceof Error && error.message ? error.message : fallback;
}

async function ackComponentActionJob(jobId: string) {
  try {
    const response = await LogHorizonShellMethods.uiActionAck(
      'component',
      jobId,
    );

    if (!response.success) {
      logger.debug('[UPDATES]', 'component action ack failed', response.error);
    }
  } catch (error) {
    logger.debug('[UPDATES]', 'component action ack failed', error);
  }
}

function getExpectedLatestVersionForAction(button: ComponentActionButton) {
  if (button.component !== 'loghorizon' || button.action !== 'install') {
    return undefined;
  }

  return (
    button.targetVersion ||
    store.get().updatesChecks[button.component].latest_version ||
    undefined
  );
}

function getDefaultSingBoxVersionVariant() {
  const systemInfo = normalizeSingBoxVariantFields(
    store.get().diagnosticsSystemInfo,
  );
  return Boolean(systemInfo.sing_box_extended) &&
    Boolean(systemInfo.sing_box_compressed)
    ? 'extended-compressed'
    : 'extended';
}

function pickDefaultSelectedVersion(
  versions: logIn.ComponentVersionItem[],
  previousTag: string,
) {
  if (previousTag && versions.some((item) => item.tag === previousTag)) {
    return previousTag;
  }

  const firstInstallable = versions.find(
    (item) => item.installable !== false && !item.is_current,
  );
  if (firstInstallable) {
    return firstInstallable.tag;
  }

  return versions[0]?.tag || '';
}

async function loadComponentVersions(
  component: logIn.ComponentName,
  forceRefresh = false,
  explicitVariant?: string,
) {
  const state = versionPickers[component];
  const variant =
    component === 'sing_box'
      ? explicitVariant || state.variant || getDefaultSingBoxVersionVariant()
      : '';
  const optionParts: string[] = [];

  if (variant) {
    optionParts.push(variant);
  }
  if (forceRefresh) {
    optionParts.push('refresh');
  }

  state.variant = variant;
  state.requestSeq += 1;
  const reqSeq = state.requestSeq;
  state.loading = true;
  state.error = '';
  renderUpdatesComponents();

  try {
    const response = await LogHorizonShellMethods.componentVersions(
      component,
      optionParts.join(':') || undefined,
    );

    if (reqSeq !== state.requestSeq) {
      return;
    }

    if (!response.success) {
      state.loading = false;
      state.loaded = true;
      state.error = response.error || _('Failed to load versions');
      renderUpdatesComponents();
      return;
    }

    const data = response.data;
    state.loading = false;
    state.loaded = true;
    state.versions = Array.isArray(data.versions) ? data.versions : [];
    state.selectedTag = pickDefaultSelectedVersion(
      state.versions,
      state.selectedTag,
    );
    state.cached = Boolean(data.cached);
    state.rateLimited = Boolean(data.rate_limited);
    state.source = data.source || '';
    state.message = data.message || '';
    state.error = data.success
      ? ''
      : data.message || _('No compatible releases found');
  } catch (error) {
    if (reqSeq !== state.requestSeq) {
      return;
    }
    state.loading = false;
    state.loaded = true;
    state.error = getErrorMessage(error, _('Failed to load versions'));
  }

  renderUpdatesComponents();
}

function toggleVersionPicker(component: logIn.ComponentName) {
  const state = versionPickers[component];
  state.open = !state.open;
  renderUpdatesComponents();

  if (state.open && !state.loaded && !state.loading) {
    void loadComponentVersions(component, false);
  }
}

function formatVersionOptionLabel(item: logIn.ComponentVersionItem) {
  const tags: string[] = [];
  if (item.is_latest) {
    tags.push(_('latest'));
  }
  if (item.is_current || item.relation === 'current') {
    tags.push(_('installed'));
  } else if (item.relation === 'older') {
    tags.push(_('rollback'));
  } else if (item.relation === 'newer') {
    tags.push(_('update'));
  }

  const datePart =
    item.published_at && item.published_at.length >= 10
      ? item.published_at.slice(0, 10)
      : '';
  const suffixParts: string[] = [];
  if (tags.length > 0) {
    suffixParts.push(tags.join(', '));
  }
  if (datePart) {
    suffixParts.push(datePart);
  }

  return suffixParts.length > 0
    ? `${item.version} (${suffixParts.join(' · ')})`
    : item.version;
}

function getVersionActionButton(
  component: logIn.ComponentName,
  variant: string,
  item: logIn.ComponentVersionItem,
): ComponentActionButton {
  let action: logIn.ComponentAction = 'install';
  let key: UpdatesActionKey = 'loghorizonInstall';

  if (component === 'loghorizon') {
    action = 'install';
    key = 'loghorizonInstall';
  } else if (component === 'sing_box') {
    if (variant === 'extended-compressed') {
      action = 'install_extended_compressed';
      key = 'singBoxInstallExtendedCompressed';
    } else {
      action = 'install_extended';
      key = 'singBoxInstallExtended';
    }
  } else if (component === 'zapret') {
    action = 'install';
    key = 'zapretInstall';
  } else if (component === 'zapret2') {
    action = 'install';
    key = 'zapret2Install';
  } else {
    action = 'install';
    key = 'byedpiInstall';
  }

  let text = _('Install');
  let icon = renderDownloadIcon24;
  if (item.relation === 'older') {
    text = _('Rollback');
    icon = renderRotateCcwIcon24;
  } else if (item.relation === 'newer') {
    text = _('Update');
    icon = renderRotateCcwIcon24;
  } else if (item.relation === 'current' || item.is_current) {
    text = _('Reinstall');
    icon = renderRotateCcwIcon24;
  }

  return {
    key,
    text,
    icon,
    component,
    action,
    targetVersion: item.tag || item.version,
  };
}

function getCheckToastMessage(status: UpdateStatus) {
  if (status === 'outdated') {
    return _('Update is available');
  }

  if (status === 'dev') {
    return _('Installed version is newer than release');
  }

  return _('Latest version is installed');
}

async function refreshSystemInfoAfterMutation() {
  await ensureSystemInfo({ force: true, silent: true });
}

function notifyActionProvidersAvailabilityChanged(
  systemInfo: StoreType['diagnosticsSystemInfo'],
) {
  if (typeof window === 'undefined' || typeof CustomEvent === 'undefined') {
    return;
  }

  window.dispatchEvent(
    new CustomEvent(LOGHORIZON_ACTION_PROVIDERS_AVAILABILITY_EVENT, {
      detail: {
        zapretInstalled: Boolean(systemInfo.zapret_installed),
        zapret2Installed: Boolean(systemInfo.zapret2_installed),
        byedpiInstalled: Boolean(systemInfo.byedpi_installed),
      },
    }),
  );
}

function reloadPageAfterLogHorizonUpdate() {
  window.setTimeout(() => {
    window.location.reload();
  }, 1200);
}

function patchSystemInfoAfterMutation(result: logIn.ComponentActionResult) {
  const systemInfo = store.get().diagnosticsSystemInfo;
  const nextSystemInfo = { ...systemInfo, loading: false, loaded: true };
  const version =
    result.current_version || result.latest_version || _('unknown');

  if (result.component === 'loghorizon' && result.action === 'install') {
    nextSystemInfo.loghorizon_version = version;
  }

  if (result.component === 'sing_box') {
    nextSystemInfo.sing_box_version = version;

    if (result.action === 'install_extended') {
      nextSystemInfo.sing_box_extended = 1;
      nextSystemInfo.sing_box_tiny = 0;
      nextSystemInfo.sing_box_compressed = 0;
      nextSystemInfo.sing_box_tailscale = 1;
    }

    if (result.action === 'install_extended_compressed') {
      nextSystemInfo.sing_box_extended = 1;
      nextSystemInfo.sing_box_tiny = 0;
      nextSystemInfo.sing_box_compressed = 1;
      nextSystemInfo.sing_box_tailscale = 1;
    }

    if (result.action === 'install_stable') {
      nextSystemInfo.sing_box_extended = 0;
      nextSystemInfo.sing_box_tiny = 0;
      nextSystemInfo.sing_box_compressed = 0;
      nextSystemInfo.sing_box_tailscale = 1;
    }

    if (result.action === 'install_tiny') {
      nextSystemInfo.sing_box_extended = 0;
      nextSystemInfo.sing_box_tiny = 1;
      nextSystemInfo.sing_box_compressed = 0;
      nextSystemInfo.sing_box_tailscale = 0;
    }
  }

  if (result.component === 'zapret') {
    nextSystemInfo.providerInfoLoaded = true;

    if (result.action === 'remove') {
      nextSystemInfo.zapret_installed = 0;
      nextSystemInfo.zapret_version = 'not installed';
    } else {
      nextSystemInfo.zapret_installed = 1;
      nextSystemInfo.zapret_version = version;
    }
  }

  if (result.component === 'zapret2') {
    nextSystemInfo.providerInfoLoaded = true;

    if (result.action === 'remove') {
      nextSystemInfo.zapret2_installed = 0;
      nextSystemInfo.zapret2_version = 'not installed';
    } else {
      nextSystemInfo.zapret2_installed = 1;
      nextSystemInfo.zapret2_version = version;
    }
  }

  if (result.component === 'byedpi') {
    nextSystemInfo.providerInfoLoaded = true;

    if (result.action === 'remove') {
      nextSystemInfo.byedpi_installed = 0;
      nextSystemInfo.byedpi_version = 'not installed';
    } else {
      nextSystemInfo.byedpi_installed = 1;
      nextSystemInfo.byedpi_version = version;
    }
  }

  const normalizedSystemInfo = normalizeSingBoxVariantFields(nextSystemInfo);

  store.set({
    diagnosticsSystemInfo: normalizedSystemInfo,
  });

  if (
    result.component === 'zapret' ||
    result.component === 'zapret2' ||
    result.component === 'byedpi'
  ) {
    notifyActionProvidersAvailabilityChanged(normalizedSystemInfo);
  }
}

async function applyCompletedComponentAction({
  key,
  result,
  notify,
}: {
  key: UpdatesActionKey;
  result: logIn.ComponentActionResult;
  notify: boolean;
}) {
  if (result.action === 'check_update') {
    setActionLoading(key, false);

    if (!shouldApplyCompletedComponentActionResult(result, notify)) {
      return;
    }

    if (
      shouldPreserveCompletedCheckResultOnNextMount({
        action: result.action,
        mounted: updatesMounted,
      })
    ) {
      preserveCheckResultsOnNextMount = true;
    }

    const status = result.status || null;

    if (status === 'latest' || status === 'outdated' || status === 'dev') {
      setCheckResult(
        result.component,
        status,
        result.latest_version || '',
        result.release_url || '',
      );
    }

    if (notify) {
      showToast(getCheckToastMessage(status), 'success');
    }
    return;
  }

  if (result.action === 'install' || result.action.startsWith('install_')) {
    const nextStatus =
      result.status === 'outdated' ||
      result.status === 'dev' ||
      result.status === 'latest'
        ? result.status
        : 'latest';
    setCheckResult(
      result.component,
      nextStatus,
      result.latest_version || '',
      result.release_url || '',
    );
  } else {
    resetCheckResult(result.component);
  }

  patchSystemInfoAfterMutation(result);
  setActionLoading(key, false);

  if (versionPickers[result.component]?.loaded) {
    const nextVariant =
      result.component === 'sing_box'
        ? result.action === 'install_extended_compressed'
          ? 'extended-compressed'
          : result.action === 'install_extended'
            ? 'extended'
            : undefined
        : undefined;
    void loadComponentVersions(result.component, false, nextVariant);
  }

  if (result.component === 'loghorizon' && result.action === 'install') {
    if (notify && result.message) {
      showToast(result.message, 'success', 1200);
    }

    if (notify) {
      reloadPageAfterLogHorizonUpdate();
    }
    return;
  }

  if (notify && result.message) {
    showToast(result.message, 'success');
  }

  void refreshSystemInfoAfterMutation();
}

async function completeComponentActionJob(
  key: UpdatesActionKey,
  jobId: string,
  response: logIn.MethodResponse<logIn.ComponentActionResult>,
) {
  if (pageUnloading) {
    setActionLoading(key, false);
    return;
  }

  const alreadyHandled = handledComponentJobs.has(jobId);

  if (alreadyHandled) {
    setActionLoading(key, false);
    return;
  }

  const shouldNotify = shouldNotifyOwnedUiAction('component', jobId);

  if (!response.success || response.data.success === false) {
    const message = response.success
      ? response.data.message || _('Failed to execute')
      : response.error || _('Failed to execute');

    if (isTransientRpcError(message)) {
      setActionLoading(key, false);
      void refreshComponentActionState();
      return;
    }

    handledComponentJobs.add(jobId);
    setActionLoading(key, false);
    if (shouldNotify) {
      showToast(message, 'error');
    }
    await ackComponentActionJob(jobId);
    return;
  }

  handledComponentJobs.add(jobId);
  await ackComponentActionJob(jobId);
  await applyCompletedComponentAction({
    key,
    result: response.data,
    notify: shouldNotify,
  });
}

async function followComponentActionState(state: logIn.ComponentActionResult) {
  const jobId = state.job_id;
  const key = getComponentActionKey(state.component, state.action);

  if (!jobId || !key || followedComponentJobs.has(jobId)) {
    return;
  }

  if (!state.running && handledComponentJobs.has(jobId)) {
    return;
  }

  followedComponentJobs.add(jobId);
  if (shouldShowLoadingForRestoredAction(state)) {
    setActionLoading(key, true);
  }

  try {
    const response = state.running
      ? await LogHorizonShellMethods.waitComponentActionJob(
          jobId,
          state.component,
          state.action,
          state.target_version || state.latest_version || undefined,
        )
      : ({
          success: true,
          data: state,
        } as logIn.MethodSuccessResponse<logIn.ComponentActionResult>);

    await completeComponentActionJob(key, jobId, response);
  } catch (error) {
    logger.error('[UPDATES]', 'followComponentActionState failed', error);
    if (!pageUnloading) {
      const message = getErrorMessage(error, _('Failed to execute'));

      setActionLoading(key, false);
      if (!isTransientRpcError(message)) {
        showToast(message, 'error');
      }
    }
  } finally {
    followedComponentJobs.delete(jobId);
  }
}

async function followAlreadyRunningComponentAction(
  button: ComponentActionButton,
) {
  const uiState = await refreshRuntimeUiState({ force: true });

  if (!uiState) {
    return false;
  }

  const state = uiState.actions.component.find(
    (item) =>
      item.running &&
      item.component === button.component &&
      item.action === button.action,
  );

  if (!state) {
    return false;
  }

  if (state.job_id) {
    markUiActionOwned('component', state.job_id);
  }
  await followComponentActionState(state);
  return true;
}

function isComponentActionAlreadyRunningError(message: string | undefined) {
  return Boolean(
    message && message.includes('Another component action is already running'),
  );
}

function handleComponentUiState(uiState: logIn.UiState) {
  for (const state of uiState.actions.component || []) {
    void followComponentActionState(state);
  }
}

async function refreshComponentActionState() {
  if (componentActionStateRefreshPromise) {
    return componentActionStateRefreshPromise;
  }

  componentActionStateRefreshPromise = (async () => {
    if (!updatesMounted) {
      return;
    }

    const state = await refreshRuntimeUiState({ force: true });

    if (!state) {
      return;
    }

    handleComponentUiState(state);
  })().finally(() => {
    componentActionStateRefreshPromise = null;
  });

  return componentActionStateRefreshPromise;
}

function startComponentActionStateWatcher() {
  if (componentActionStateUnsubscribe) {
    return;
  }

  componentActionStateUnsubscribe = subscribeRuntimeUiState((uiState) => {
    if (updatesMounted) {
      handleComponentUiState(uiState);
    }
  });
}

function stopComponentActionStateWatcher() {
  if (!componentActionStateUnsubscribe) {
    return;
  }

  componentActionStateUnsubscribe();
  componentActionStateUnsubscribe = null;
}

async function handleComponentAction(button: ComponentActionButton) {
  if (!beginComponentAction(button)) {
    return;
  }

  let jobId = '';
  let ownsJobFollow = false;

  try {
    const startResponse = await LogHorizonShellMethods.componentActionStart(
      button.component,
      button.action,
      button.targetVersion,
    );

    if (!startResponse.success) {
      if (isComponentActionAlreadyRunningError(startResponse.error)) {
        setActionLoading(button.key, false);
        if (!(await followAlreadyRunningComponentAction(button))) {
          await refreshComponentActionState();
        }
        return;
      }

      if (isTransientRpcError(startResponse.error)) {
        if (!(await followAlreadyRunningComponentAction(button))) {
          setActionLoading(button.key, false);
          await refreshComponentActionState();
        }
        return;
      }

      throw new Error(startResponse.error);
    }

    jobId = startResponse.data.job_id;
    markUiActionOwned('component', jobId);
    if (followedComponentJobs.has(jobId)) {
      return;
    }

    followedComponentJobs.add(jobId);
    ownsJobFollow = true;

    const response = await LogHorizonShellMethods.waitComponentActionJob(
      jobId,
      button.component,
      button.action,
      getExpectedLatestVersionForAction(button),
    );

    await completeComponentActionJob(button.key, jobId, response);
  } catch (error) {
    logger.error('[UPDATES]', 'handleComponentAction failed', error);
    if (!pageUnloading) {
      const message = getErrorMessage(error, _('Failed to execute'));

      setActionLoading(button.key, false);
      if (!isTransientRpcError(message)) {
        showToast(message, 'error');
      }
      void refreshComponentActionState();
    }
  } finally {
    if (ownsJobFollow) {
      followedComponentJobs.delete(jobId);
    }
  }
}

function getCheckAction(
  component: logIn.ComponentName,
  key: UpdatesActionKey,
): ComponentActionButton {
  return {
    key,
    text: _('Check update'),
    icon: renderSearchIcon24,
    component,
    action: 'check_update',
  };
}

function getInstallAction(
  component: logIn.ComponentName,
  key: UpdatesActionKey,
  installed: boolean,
): ComponentActionButton {
  return {
    key,
    text: installed ? _('Update') : _('Install'),
    icon: installed ? renderRotateCcwIcon24 : renderDownloadIcon24,
    component,
    action: 'install',
  };
}

function getInstalledUpdateActions(
  component: logIn.ComponentName,
  checkKey: UpdatesActionKey,
  installKey: UpdatesActionKey,
  installed = true,
) {
  if (!installed) {
    return [];
  }

  const actions = [getCheckAction(component, checkKey)];
  if (shouldShowInstallAfterCheck(component)) {
    actions.push(getInstallAction(component, installKey, true));
  }
  return actions;
}

function getOptionalComponentActions({
  component,
  installed,
  checkKey,
  installKey,
  removeKey,
}: {
  component: 'zapret' | 'zapret2' | 'byedpi';
  installed: boolean;
  checkKey: UpdatesActionKey;
  installKey: UpdatesActionKey;
  removeKey: UpdatesActionKey;
}) {
  if (!installed) {
    return [getInstallAction(component, installKey, false)];
  }

  return [
    ...getInstalledUpdateActions(component, checkKey, installKey),
    {
      key: removeKey,
      text: _('Remove'),
      icon: renderXIcon24,
      component,
      action: 'remove' as const,
    },
  ];
}

function getComponentCards(): ComponentCard[] {
  const systemInfo = normalizeSingBoxVariantFields(
    store.get().diagnosticsSystemInfo,
  );
  const systemInfoLoading = isSystemInfoLoading();
  const zapretInstalled = Boolean(systemInfo.zapret_installed);
  const zapret2Installed = Boolean(systemInfo.zapret2_installed);
  const byedpiInstalled = Boolean(systemInfo.byedpi_installed);
  const singBoxInstalled = !isNotInstalled(systemInfo.sing_box_version);
  const singBoxStable =
    singBoxInstalled &&
    !systemInfo.sing_box_extended &&
    !systemInfo.sing_box_tiny;
  const singBoxExtended =
    Boolean(systemInfo.sing_box_extended) && !systemInfo.sing_box_compressed;
  const singBoxExtendedCompressed =
    Boolean(systemInfo.sing_box_extended) &&
    Boolean(systemInfo.sing_box_compressed);
  const singBoxTiny = Boolean(systemInfo.sing_box_tiny);

  const loghorizonActions = getInstalledUpdateActions(
    'loghorizon',
    'loghorizonCheck',
    'loghorizonInstall',
  );
  const singBoxActions = getInstalledUpdateActions(
    'sing_box',
    'singBoxCheck',
    'singBoxInstall',
    singBoxInstalled,
  );

  // Add Sing-box variant actions (only show names, no 'Install' prefix)
  if (!singBoxStable) {
    singBoxActions.push({
      key: 'singBoxInstallStable',
      text: 'Stable',
      icon: renderDownloadIcon24,
      component: 'sing_box',
      action: 'install_stable',
    });
  }
  if (!singBoxTiny) {
    singBoxActions.push({
      key: 'singBoxInstallTiny',
      text: 'Tiny',
      icon: renderDownloadIcon24,
      component: 'sing_box',
      action: 'install_tiny',
    });
  }
  if (!singBoxExtended) {
    singBoxActions.push({
      key: 'singBoxInstallExtended',
      text: 'Extended',
      icon: renderDownloadIcon24,
      component: 'sing_box',
      action: 'install_extended',
    });
  }
  if (!singBoxExtendedCompressed) {
    singBoxActions.push({
      key: 'singBoxInstallExtendedCompressed',
      text: 'Extended compressed',
      icon: renderDownloadIcon24,
      component: 'sing_box',
      action: 'install_extended_compressed',
    });
  }

  const zapretActions = getOptionalComponentActions({
    component: 'zapret',
    installed: zapretInstalled,
    checkKey: 'zapretCheck',
    installKey: 'zapretInstall',
    removeKey: 'zapretRemove',
  });
  const zapret2Actions = getOptionalComponentActions({
    component: 'zapret2',
    installed: zapret2Installed,
    checkKey: 'zapret2Check',
    installKey: 'zapret2Install',
    removeKey: 'zapret2Remove',
  });
  const byedpiActions = getOptionalComponentActions({
    component: 'byedpi',
    installed: byedpiInstalled,
    checkKey: 'byedpiCheck',
    installKey: 'byedpiInstall',
    removeKey: 'byedpiRemove',
  });

  return [
    {
      component: 'loghorizon',
      column: 0,
      title: 'logIn',
      version: systemInfoLoading
        ? _('Loading...')
        : normalizeCompiledVersion(systemInfo.loghorizon_version),
      latestVersion: getLatestVersion('loghorizon'),
      releaseUrl: getGitHubReleaseUrl('loghorizon'),
      actions: loghorizonActions,
    },
    {
      component: 'sing_box',
      column: 0,
      title: 'Sing-box',
      version: systemInfoLoading
        ? _('Loading...')
        : formatSingBoxVersion(systemInfo),
      latestVersion: getLatestVersion('sing_box'),
      releaseUrl: getGitHubReleaseUrl('sing_box'),
      actions: singBoxActions,
    },
    {
      component: 'zapret',
      column: 1,
      title: 'Zapret',
      version: systemInfoLoading
        ? _('Loading...')
        : zapretInstalled
          ? systemInfo.zapret_version
          : _('Not installed'),
      latestVersion: getLatestVersion('zapret'),
      releaseUrl: getGitHubReleaseUrl('zapret'),
      actions: zapretActions,
    },
    {
      component: 'zapret2',
      column: 1,
      title: 'Zapret2',
      version: systemInfoLoading
        ? _('Loading...')
        : zapret2Installed
          ? systemInfo.zapret2_version
          : _('Not installed'),
      latestVersion: getLatestVersion('zapret2'),
      releaseUrl: getGitHubReleaseUrl('zapret2'),
      actions: zapret2Actions,
    },
    {
      component: 'byedpi',
      column: 1,
      title: 'ByeDPI',
      version: systemInfoLoading
        ? _('Loading...')
        : byedpiInstalled
          ? systemInfo.byedpi_version
          : _('Not installed'),
      latestVersion: getLatestVersion('byedpi'),
      releaseUrl: getGitHubReleaseUrl('byedpi'),
      actions: byedpiActions,
    },
  ];
}

function renderComponentCard(card: ComponentCard) {
  const updatesActions = store.get().updatesActions;
  const anyActionLoading = isAnyActionLoading();
  const serviceRuntimeActionLoading = isServiceRuntimeActionLoading();
  const systemInfoLoading = isSystemInfoLoading();

  // 1. Header (displays Title, Current Version, no badges)
  const headerChildren: Node[] = [
    E('b', { class: 'lgh_updates-page__component__title' }, card.title),
    E(
      'span',
      { class: 'lgh_updates-page__component__header-version' },
      card.version,
    ),
  ];
  const header = E(
    'div',
    { class: 'lgh_updates-page__component__header' },
    headerChildren,
  );

  // 2. Details (renders status messages for check results)
  const detailsChildren: Node[] = [];
  const checkResult = getVisibleCheckResult(card.component);

  if (checkResult && checkResult.status) {
    let labelText = '';
    const latestValueNodes: Node[] = [];

    if (checkResult.status === 'outdated') {
      labelText = _('Update is available:');
      const versionToShow =
        checkResult.latest_version || card.latestVersion || card.version;

      const safeUrl = safeGitHubReleaseUrl(checkResult.release_url);
      if (safeUrl) {
        latestValueNodes.push(
          E(
            'a',
            {
              class: 'lgh_updates-page__component__release-version-link',
              href: safeUrl,
              target: '_blank',
              rel: 'noopener noreferrer',
            },
            versionToShow || _('Open'),
          ),
        );
      } else if (versionToShow) {
        latestValueNodes.push(document.createTextNode(versionToShow));
      }
    } else if (checkResult.status === 'latest') {
      labelText = _('Latest version is installed');
    } else if (checkResult.status === 'dev') {
      labelText = `${_('Installed version is newer than release')}. ${_('Latest version:')}`;
      const versionToShow = checkResult.latest_version || card.latestVersion;

      const safeDevUrl = safeGitHubReleaseUrl(checkResult.release_url);
      if (safeDevUrl) {
        latestValueNodes.push(
          E(
            'a',
            {
              class: 'lgh_updates-page__component__release-version-link',
              href: safeDevUrl,
              target: '_blank',
              rel: 'noopener noreferrer',
            },
            versionToShow || _('Open'),
          ),
        );
      } else if (versionToShow) {
        latestValueNodes.push(document.createTextNode(versionToShow));
      }
    }

    if (labelText) {
      const rowChildren: Node[] = [
        E(
          'span',
          { class: 'lgh_updates-page__component__info-label' },
          labelText,
        ),
      ];
      if (latestValueNodes.length > 0) {
        rowChildren.push(
          E(
            'span',
            {
              class:
                'lgh_updates-page__component__info-value lgh_updates-page__component__info-value--latest',
            },
            latestValueNodes,
          ),
        );
      }

      detailsChildren.push(
        E(
          'div',
          { class: 'lgh_updates-page__component__info-row' },
          rowChildren,
        ),
      );
    }
  }

  const detailsContainer =
    detailsChildren.length > 0
      ? E(
          'div',
          { class: 'lgh_updates-page__component__details' },
          detailsChildren,
        )
      : null;

  // 3. Actions classification
  const primaryActions: ComponentActionButton[] = [];
  const dangerActions: ComponentActionButton[] = [];
  const variantActions: ComponentActionButton[] = [];

  card.actions.forEach((action) => {
    if (action.action === 'remove') {
      dangerActions.push(action);
    } else if (action.action.startsWith('install_')) {
      variantActions.push(action);
    } else {
      primaryActions.push(action);
    }
  });

  const actionElements: Node[] = [];

  // Render primary and danger buttons in a main row
  const primaryButtons = primaryActions.map((action) => {
    const loading = updatesActions[action.key].loading;
    const isUpdateOrInstall = action.action === 'install';

    return renderButton({
      classNames: isUpdateOrInstall ? ['cbi-button-save'] : [],
      text: action.text,
      icon: action.icon,
      loading,
      disabled:
        systemInfoLoading ||
        serviceRuntimeActionLoading ||
        (anyActionLoading && !loading),
      onClick: () => void handleComponentAction(action),
    });
  });

  const dangerButtons = dangerActions.map((action) => {
    const loading = updatesActions[action.key].loading;

    return renderButton({
      classNames: ['cbi-button-remove'],
      text: action.text,
      icon: action.icon,
      loading,
      disabled:
        systemInfoLoading ||
        serviceRuntimeActionLoading ||
        (anyActionLoading && !loading),
      onClick: () => void handleComponentAction(action),
    });
  });

  const versionPicker = versionPickers[card.component];
  const versionsToggleButton = renderButton({
    classNames: [
      'lgh_updates-page__component__versions-toggle',
      ...(versionPicker.open
        ? ['lgh_updates-page__component__versions-toggle--open']
        : []),
    ],
    text: _('Versions'),
    icon: renderSquareChartGanttIcon24,
    disabled: systemInfoLoading,
    onClick: () => toggleVersionPicker(card.component),
  });

  if (
    primaryButtons.length > 0 ||
    dangerButtons.length > 0 ||
    versionsToggleButton
  ) {
    actionElements.push(
      E('div', { class: 'lgh_updates-page__component__actions-main' }, [
        ...primaryButtons,
        versionsToggleButton,
        ...dangerButtons,
      ]),
    );
  }

  if (versionPicker.open) {
    const pickerChildren: Node[] = [];

    if (card.component === 'sing_box') {
      const currentVariant =
        versionPicker.variant || getDefaultSingBoxVersionVariant();
      pickerChildren.push(
        E('div', { class: 'lgh_updates-page__component__version-variants' }, [
          E(
            'button',
            {
              type: 'button',
              class: [
                'lgh_updates-page__component__version-pill',
                currentVariant === 'extended'
                  ? 'lgh_updates-page__component__version-pill--active'
                  : '',
              ]
                .filter(Boolean)
                .join(' '),
              disabled: versionPicker.loading,
              click: () => {
                if (currentVariant !== 'extended') {
                  void loadComponentVersions('sing_box', false, 'extended');
                }
              },
            },
            'Extended',
          ),
          E(
            'button',
            {
              type: 'button',
              class: [
                'lgh_updates-page__component__version-pill',
                currentVariant === 'extended-compressed'
                  ? 'lgh_updates-page__component__version-pill--active'
                  : '',
              ]
                .filter(Boolean)
                .join(' '),
              disabled: versionPicker.loading,
              click: () => {
                if (currentVariant !== 'extended-compressed') {
                  void loadComponentVersions(
                    'sing_box',
                    false,
                    'extended-compressed',
                  );
                }
              },
            },
            'Extended compressed',
          ),
        ]),
      );
    }

    if (versionPicker.loading) {
      pickerChildren.push(
        E(
          'div',
          { class: 'lgh_updates-page__component__version-note' },
          _('Loading available versions...'),
        ),
      );
    } else if (versionPicker.error && versionPicker.versions.length === 0) {
      pickerChildren.push(
        E('div', { class: 'lgh_updates-page__component__version-error' }, [
          E('span', {}, versionPicker.error),
          renderButton({
            text: _('Retry'),
            icon: renderRotateCcwIcon24,
            onClick: () => void loadComponentVersions(card.component, true),
          }),
        ]),
      );
    } else if (versionPicker.versions.length > 0) {
      const selectedItem =
        versionPicker.versions.find(
          (item) => item.tag === versionPicker.selectedTag,
        ) || versionPicker.versions[0];
      const versionAction = getVersionActionButton(
        card.component,
        versionPicker.variant || getDefaultSingBoxVersionVariant(),
        selectedItem,
      );
      const versionActionLoading = updatesActions[versionAction.key].loading;

      const selectEl = E(
        'select',
        {
          class: 'lgh_updates-page__component__version-select',
          'aria-label': _('Select version'),
          disabled:
            systemInfoLoading ||
            serviceRuntimeActionLoading ||
            anyActionLoading,
        },
        versionPicker.versions.map((item) =>
          E(
            'option',
            {
              value: item.tag,
              selected: item.tag === selectedItem.tag,
            },
            formatVersionOptionLabel(item),
          ),
        ),
      ) as HTMLSelectElement;
      selectEl.value = selectedItem.tag;
      selectEl.onchange = () => {
        versionPicker.selectedTag = selectEl.value;
        renderUpdatesComponents();
      };

      const writable = isUpdatesViewWritable();
      const installSelectedButton = renderButton({
        classNames:
          selectedItem.relation === 'older'
            ? ['lgh_updates-page__component__version-rollback']
            : ['cbi-button-save'],
        text: versionAction.text,
        icon: versionAction.icon,
        loading: versionActionLoading,
        disabled:
          !writable ||
          selectedItem.installable === false ||
          systemInfoLoading ||
          serviceRuntimeActionLoading ||
          (anyActionLoading && !versionActionLoading),
        onClick: () => {
          if (!writable) return;
          if (
            selectedItem.relation === 'older' &&
            typeof window !== 'undefined' &&
            typeof window.confirm === 'function' &&
            !window.confirm(
              `${_('Rollback')} ${card.title} -> ${selectedItem.version}?`,
            )
          ) {
            return;
          }
          void handleComponentAction(versionAction);
        },
      });

      const refreshVersionsButton = renderButton({
        classNames: ['lgh_updates-page__component__version-refresh'],
        text: '',
        icon: renderRotateCcwIcon24,
        disabled: versionPicker.loading || anyActionLoading,
        onClick: () => void loadComponentVersions(card.component, true),
      });
      refreshVersionsButton.setAttribute('title', _('Refresh versions'));
      refreshVersionsButton.setAttribute('aria-label', _('Refresh versions'));

      pickerChildren.push(
        E('div', { class: 'lgh_updates-page__component__version-controls' }, [
          selectEl,
          ...(writable ? [installSelectedButton] : []),
          refreshVersionsButton,
        ]),
      );

      const metaNodes: Node[] = [];
      const safeItemUrl = safeGitHubReleaseUrl(selectedItem.release_url);
      if (safeItemUrl) {
        metaNodes.push(
          E(
            'a',
            {
              class: 'lgh_updates-page__component__release-version-link',
              href: safeItemUrl,
              target: '_blank',
              rel: 'noopener noreferrer',
            },
            _('Release notes'),
          ),
        );
      }

      if (versionPicker.rateLimited) {
        metaNodes.push(
          E(
            'span',
            { class: 'lgh_updates-page__component__version-warn' },
            selectedItem.installable === false
              ? _(
                  'GitHub API rate limit reached; installation is temporarily unavailable',
                )
              : _('GitHub API rate limit reached; using cached releases'),
          ),
        );
      } else if (versionPicker.cached) {
        metaNodes.push(
          E(
            'span',
            { class: 'lgh_updates-page__component__version-note' },
            _('Loaded from router cache'),
          ),
        );
      } else if (card.component === 'sing_box') {
        metaNodes.push(
          E(
            'span',
            { class: 'lgh_updates-page__component__version-note' },
            _('Compatible sing-box-extended releases (<= 1.13)'),
          ),
        );
      }

      if (metaNodes.length > 0) {
        pickerChildren.push(
          E(
            'div',
            { class: 'lgh_updates-page__component__version-meta' },
            metaNodes,
          ),
        );
      }
    } else {
      pickerChildren.push(
        E('div', { class: 'lgh_updates-page__component__version-controls' }, [
          E(
            'span',
            { class: 'lgh_updates-page__component__version-note' },
            _('No compatible releases found'),
          ),
          renderButton({
            classNames: ['lgh_updates-page__component__version-refresh'],
            text: _('Refresh versions'),
            icon: renderRotateCcwIcon24,
            disabled: versionPicker.loading || anyActionLoading,
            onClick: () => void loadComponentVersions(card.component, true),
          }),
        ]),
      );
    }

    actionElements.push(
      E(
        'div',
        { class: 'lgh_updates-page__component__versions' },
        pickerChildren,
      ),
    );
  }

  // Render variant buttons if any
  if (variantActions.length > 0) {
    const variantButtons = variantActions.map((action) => {
      const loading = updatesActions[action.key].loading;
      return renderButton({
        text: action.text,
        icon: action.icon,
        loading,
        disabled:
          systemInfoLoading ||
          serviceRuntimeActionLoading ||
          (anyActionLoading && !loading),
        onClick: () => void handleComponentAction(action),
      });
    });

    actionElements.push(
      E('div', { class: 'lgh_updates-page__component__variants' }, [
        E(
          'div',
          { class: 'lgh_updates-page__component__variants-title' },
          _('Install another build:'),
        ),
        E(
          'div',
          { class: 'lgh_updates-page__component__variants-buttons' },
          variantButtons,
        ),
      ]),
    );
  }

  const actionsContainer = E(
    'div',
    {
      class: [
        'lgh_updates-page__component__actions',
        detailsContainer
          ? 'lgh_updates-page__component__actions--with-details'
          : '',
      ]
        .filter(Boolean)
        .join(' '),
    },
    actionElements,
  );

  const cardChildren: Node[] = [header];
  if (detailsContainer) {
    cardChildren.push(detailsContainer);
  }
  cardChildren.push(actionsContainer);

  return E('div', { class: 'lgh_updates-page__component' }, cardChildren);
}

function renderUpdatesComponents() {
  const container = document.getElementById('lgh_updates-components');

  if (!container) {
    return;
  }

  const columns = [[], []] as Node[][];
  getComponentCards().forEach((card) => {
    columns[card.column].push(renderComponentCard(card));
  });

  return preserveScrollForPage(() => {
    container.replaceChildren(
      E('div', { class: 'lgh_updates-page__components-column' }, columns[0]),
      E('div', { class: 'lgh_updates-page__components-column' }, columns[1]),
    );
  });
}

function onStoreUpdate(
  _next: StoreType,
  _prev: StoreType,
  diff: Partial<StoreType>,
) {
  if (
    diff.diagnosticsSystemInfo ||
    diff.updatesActions ||
    diff.updatesChecks ||
    diff.diagnosticsActions ||
    diff.servicesInfoWidget
  ) {
    renderUpdatesComponents();
  }
}

function applyComponentUpdateCheckCache(
  componentUpdateCheckCache: logIn.ComponentUpdateCheckCache,
) {
  componentUpdateCheckCacheResolved = true;

  if (componentUpdateCheckCache.enabled) {
    store.reset(['updatesChecks']);
    applyCachedCheckResults(componentUpdateCheckCache.results);
  }

  if (
    shouldResetCheckResultsOnMount({
      anyActionLoading: isAnyActionLoading(),
      preserveCheckResultsOnNextMount,
      persistentCacheEnabled: componentUpdateCheckCache.enabled,
    })
  ) {
    store.reset(['updatesChecks']);
  }
}

async function onPageMount() {
  onPageUnmount();

  updatesMounted = true;
  updatesMountId += 1;
  const mountId = updatesMountId;
  const cachedRuntimeState = getCachedRuntimeUiState();
  const hasRuntimeSnapshot = Boolean(cachedRuntimeState);
  const needsFreshStateBeforeRender =
    shouldRefreshComponentStateBeforeRender(cachedRuntimeState);
  const runtimeStateRefreshPromise =
    !hasRuntimeSnapshot || needsFreshStateBeforeRender
      ? refreshRuntimeUiState({ force: true })
      : null;
  const prefetchedComponentUpdateCheckCache = componentUpdateCheckCacheSnapshot;

  if (prefetchedComponentUpdateCheckCache) {
    applyComponentUpdateCheckCache(prefetchedComponentUpdateCheckCache);
  }

  renderUpdatesComponents();

  const componentUpdateCheckCache = await loadComponentUpdateCheckCache({
    force: Boolean(prefetchedComponentUpdateCheckCache),
  });

  if (!updatesMounted || mountId !== updatesMountId) {
    return;
  }

  applyComponentUpdateCheckCache(componentUpdateCheckCache);
  preserveCheckResultsOnNextMount = false;
  renderUpdatesComponents();

  if (runtimeStateRefreshPromise) {
    await runtimeStateRefreshPromise;

    if (!updatesMounted || mountId !== updatesMountId) {
      return;
    }
  }

  store.subscribe(onStoreUpdate);
  startComponentActionStateWatcher();
  renderUpdatesComponents();
  void ensureSystemInfo();
  if (hasRuntimeSnapshot) {
    void refreshRuntimeUiState({ force: true });
  }
}

function onPageUnmount() {
  updatesMounted = false;
  updatesMountId += 1;
  stopComponentActionStateWatcher();
  store.unsubscribe(onStoreUpdate);
}

function registerLifecycleListeners() {
  if (updatesLifecycleRegistered) {
    return;
  }

  updatesLifecycleRegistered = true;

  store.subscribe((next, prev, diff) => {
    if (
      diff.tabService &&
      next.tabService.current !== prev.tabService.current
    ) {
      const isUpdatesVisible = next.tabService.current === 'updates';

      if (isUpdatesVisible) {
        return onPageMount();
      }

      if (updatesMounted) {
        return onPageUnmount();
      }
    }
  });
}

export async function initController(): Promise<void> {
  if (updatesControllerInitialized) {
    return;
  }

  updatesControllerInitialized = true;
  void loadComponentUpdateCheckCache();

  onMount('updates-status').then(() => {
    logger.debug('[UPDATES]', 'initController', 'onMount');
    registerLifecycleListeners();
    if (
      store.get().tabService.current === 'updates' ||
      isActiveLuciTab('updates')
    ) {
      onPageMount();
    }
  });
}

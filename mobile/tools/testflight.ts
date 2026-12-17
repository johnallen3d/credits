// Auto-bumps CFBundleVersion, builds the production Exact iOS archive with
// ITSAppUsesNonExemptEncryption=false, wraps it into an .xcarchive, and uploads
// to Internal TestFlight via `xcodebuild -exportArchive` using an App Store
// Connect .p8 API key (cloud-managed distribution signing).
//
// Usage:
//   bun tools/testflight.ts [--validate-only] [--version X.Y.Z] [--build-number N]
//                           [--if-due <days>] [--pull] [--install-agent [--days N]]
import { spawnSync } from 'node:child_process';
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from 'node:fs';
import { homedir, tmpdir } from 'node:os';
import { basename, dirname, join, resolve } from 'node:path';

interface AscConfig {
  keyId: string;
  issuerId: string;
  keyPath: string;
}

interface UploadState {
  lastUploadedAt: string;
  version: string;
  buildNumber: string;
  commit?: string;
}

const DEFAULT_VERSION = '1.0.0';
const DEFAULT_RENEWAL_DAYS = 60;
const AGENT_LABEL = 'com.johnallen3d.credits-testflight';

const mobileDir = resolve(import.meta.dir, '..');
const repoRoot = resolve(mobileDir, '..');
const appJson = JSON.parse(readFileSync(join(mobileDir, 'app.json'), 'utf8'));
const bundleId: string = appJson.app?.id ?? appJson.id;
const appName: string = appJson.app?.name ?? appJson.name ?? 'Credits';
const team = process.env.DEVELOPMENT_TEAM?.trim();

function usage(): string {
  return [
    'Usage: bun tools/testflight.ts [options]',
    '',
    'Options:',
    '  --validate-only       Validate with App Store Connect without uploading a build',
    `  --version <X.Y.Z>     Marketing version (CFBundleShortVersionString; default ${DEFAULT_VERSION})`,
    '  --build-number <N>    Explicit CFBundleVersion (default: UTC YYYYMMDD.<sec>)',
    `  --if-due [days]       Skip upload if last upload was less than <days> ago (default ${DEFAULT_RENEWAL_DAYS})`,
    '  --pull                Fast-forward git main before building when clean and on main',
    '  --install-agent       Install/reload the macOS LaunchAgent for automatic 60-day renewal',
    `  --days <N>            Renewal interval in days for --install-agent (default ${DEFAULT_RENEWAL_DAYS})`,
    '  --repo <path>         Repository checkout path for --install-agent (default current repo)',
    '  -h, --help            Show this help',
    '',
    'Authentication (in priority order):',
    '  1. ASC_KEY_ID / ASC_ISSUER_ID / ASC_KEY_PATH (or EXACT_ASC_KEY_ID / EXACT_ASC_ISSUER_ID),',
    '     or ASC_PRIVATE_KEY (key contents; Doppler credits/prd via mobile:testflight)',
    '  2. ~/.appstoreconnect/credits-testflight.json ({ keyId, issuerId, keyPath? })',
    '     Key file searched in ~/.appstoreconnect/private_keys/AuthKey_<KEY_ID>.p8',
  ].join('\n');
}

function parseArgs(argv: string[]) {
  let validateOnly = false;
  let version = process.env.EXACT_VERSION?.trim() || DEFAULT_VERSION;
  let buildNumber = process.env.EXACT_BUILD_NUMBER?.trim() || '';
  let ifDueDays: number | null = null;
  let pull = false;
  let installAgent = false;
  let agentDays = DEFAULT_RENEWAL_DAYS;
  let agentRepo = repoRoot;

  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg === '-h' || arg === '--help') {
      console.log(usage());
      process.exit(0);
    } else if (arg === '--validate-only') {
      validateOnly = true;
    } else if (arg === '--version') {
      version = argv[++i] ?? '';
      if (!version) fail('--version requires a value');
    } else if (arg === '--build-number') {
      buildNumber = argv[++i] ?? '';
      if (!buildNumber) fail('--build-number requires a value');
    } else if (arg === '--if-due') {
      const next = argv[i + 1];
      if (next && /^\d+(\.\d+)?$/.test(next)) {
        ifDueDays = Number(argv[++i]);
      } else {
        ifDueDays = DEFAULT_RENEWAL_DAYS;
      }
    } else if (arg === '--pull') {
      pull = true;
    } else if (arg === '--install-agent') {
      installAgent = true;
    } else if (arg === '--days') {
      const raw = argv[++i];
      if (!raw || !/^\d+$/.test(raw) || Number(raw) < 1) fail('--days requires a positive integer');
      agentDays = Number(raw);
    } else if (arg === '--repo') {
      const raw = argv[++i];
      if (!raw) fail('--repo requires a path');
      agentRepo = resolve(raw);
    } else {
      fail(`Unknown argument: ${arg}\n\n${usage()}`);
    }
  }

  return { validateOnly, version, buildNumber, ifDueDays, pull, installAgent, agentDays, agentRepo };
}

function fail(message: string): never {
  console.error(message);
  process.exit(1);
}

function xmlEscape(value: string): string {
  return value
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&apos;');
}

function run(cmd: string, args: string[], opts: { cwd?: string; env?: NodeJS.ProcessEnv; inherit?: boolean } = {}) {
  const res = spawnSync(cmd, args, {
    cwd: opts.cwd,
    env: opts.env,
    encoding: 'utf8',
    stdio: opts.inherit ? 'inherit' : 'pipe',
  });
  if (res.status !== 0) {
    const detail = opts.inherit ? '' : `\n${[res.stdout, res.stderr].filter(Boolean).join('\n').trim()}`;
    fail(`${cmd} ${args[0] ?? ''} failed (exit ${res.status ?? 'signal'})${detail}`);
  }
  return res;
}

function stateFilePath(): string {
  const base = process.env.XDG_STATE_HOME || join(homedir(), '.local/state');
  return join(base, 'credits-testflight', 'last-upload.json');
}

function readUploadState(): UploadState | null {
  const path = stateFilePath();
  if (!existsSync(path)) return null;
  try {
    return JSON.parse(readFileSync(path, 'utf8'));
  } catch {
    return null;
  }
}

function writeUploadState(state: UploadState) {
  const path = stateFilePath();
  mkdirSync(dirname(path), { recursive: true });
  writeFileSync(path, `${JSON.stringify(state, null, 2)}\n`);
}

function nextBuildNumber(now = new Date()): string {
  const yyyy = String(now.getUTCFullYear());
  const mm = String(now.getUTCMonth() + 1).padStart(2, '0');
  const dd = String(now.getUTCDate()).padStart(2, '0');
  const secOfDay = now.getUTCHours() * 3600 + now.getUTCMinutes() * 60 + now.getUTCSeconds() + 1;
  return `${yyyy}${mm}${dd}.${secOfDay}`;
}

function resolveAscConfig(): AscConfig {
  const configPath = process.env.ASC_CONFIG_PATH || join(homedir(), '.appstoreconnect', 'credits-testflight.json');
  let fileCfg: Partial<AscConfig> = {};
  if (existsSync(configPath)) {
    try {
      fileCfg = JSON.parse(readFileSync(configPath, 'utf8'));
    } catch (err) {
      fail(`Failed to parse ${configPath}: ${err}`);
    }
  }

  const keyId = process.env.ASC_KEY_ID?.trim() || process.env.EXACT_ASC_KEY_ID?.trim() || fileCfg.keyId?.trim();
  const issuerId =
    process.env.ASC_ISSUER_ID?.trim() || process.env.EXACT_ASC_ISSUER_ID?.trim() || fileCfg.issuerId?.trim();

  if (!keyId || !issuerId) {
    fail(
      [
        'Missing App Store Connect API credentials.',
        `Set ASC_KEY_ID and ASC_ISSUER_ID, or create ${configPath} with:`,
        '  { "keyId": "<KEY_ID>", "issuerId": "<ISSUER_ID>" }',
      ].join('\n'),
    );
  }

  const explicitKeyPath = process.env.ASC_KEY_PATH?.trim() || fileCfg.keyPath?.trim();
  const keyContents = process.env.ASC_PRIVATE_KEY?.trim();
  if (keyContents && !process.env.ASC_KEY_PATH?.trim()) {
    // Key supplied via env (Doppler): write it to a private temp dir, removed on exit/signal.
    const keyDir = mkdtempSync(join(tmpdir(), 'credits-asc-key-'));
    const cleanup = () => rmSync(keyDir, { recursive: true, force: true });
    process.on('exit', cleanup);
    for (const sig of ['SIGINT', 'SIGTERM', 'SIGHUP'] as const) {
      process.on(sig, () => process.exit(1));
    }
    const envKeyPath = join(keyDir, `AuthKey_${keyId}.p8`);
    writeFileSync(envKeyPath, `${keyContents}\n`, { mode: 0o600 });
    return { keyId, issuerId, keyPath: envKeyPath };
  }
  const candidates = [
    ...(explicitKeyPath ? [resolve(explicitKeyPath)] : []),
    ...(process.env.API_PRIVATE_KEYS_DIR ? [join(process.env.API_PRIVATE_KEYS_DIR, `AuthKey_${keyId}.p8`)] : []),
    join(homedir(), '.appstoreconnect/private_keys', `AuthKey_${keyId}.p8`),
    join(homedir(), '.private_keys', `AuthKey_${keyId}.p8`),
    join(homedir(), 'private_keys', `AuthKey_${keyId}.p8`),
  ];

  const keyPath = candidates.find((p) => existsSync(p));
  if (!keyPath) {
    fail(`Cannot find AuthKey_${keyId}.p8. Checked:\n  ${candidates.join('\n  ')}`);
  }

  return { keyId, issuerId, keyPath };
}

function readPlistString(plistPath: string, key: string): string {
  const res = run('plutil', ['-extract', key, 'raw', '-o', '-', plistPath]);
  return (res.stdout ?? '').trim();
}

function maybePullMain() {
  const branch = spawnSync('git', ['-C', repoRoot, 'rev-parse', '--abbrev-ref', 'HEAD'], { encoding: 'utf8' });
  if (branch.status !== 0 || branch.stdout.trim() !== 'main') {
    console.log(`Skipping git pull (current branch is "${branch.stdout.trim() || 'unknown'}", not main).`);
    return;
  }
  const status = spawnSync('git', ['-C', repoRoot, 'status', '--porcelain'], { encoding: 'utf8' });
  if (status.status !== 0 || status.stdout.trim().length > 0) {
    console.log('Skipping git pull (working tree is not clean).');
    return;
  }
  console.log('Fast-forwarding main from origin...');
  const pull = spawnSync('git', ['-C', repoRoot, 'pull', '--ff-only', 'origin', 'main'], { stdio: 'inherit' });
  if (pull.status !== 0) {
    console.warn('Warning: git pull --ff-only failed; continuing with local checkout.');
  }
}

function gitHeadShort(): string | undefined {
  const res = spawnSync('git', ['-C', repoRoot, 'rev-parse', '--short', 'HEAD'], { encoding: 'utf8' });
  return res.status === 0 ? res.stdout.trim() : undefined;
}

function installLaunchAgent(days: number, targetRepo: string) {
  if (process.platform !== 'darwin') {
    fail('--install-agent can only be run on macOS.');
  }

  const miseWhich = spawnSync('which', ['mise'], { encoding: 'utf8' });
  const miseBin =
    (miseWhich.status === 0 ? miseWhich.stdout.trim() : '') ||
    ['/opt/homebrew/bin/mise', '/usr/local/bin/mise', join(homedir(), '.local/bin/mise')].find((p) => existsSync(p));
  if (!miseBin) {
    fail('Could not locate `mise` binary for the LaunchAgent.');
  }

  const home = homedir();
  const user = process.env.USER || basename(home);
  const agentsDir = join(home, 'Library/LaunchAgents');
  const logsDir = join(home, 'Library/Logs');
  const plistPath = join(agentsDir, `${AGENT_LABEL}.plist`);
  const logPath = join(logsDir, `${AGENT_LABEL}.log`);
  const envPath = [
    join(home, '.local/share/mise/shims'),
    join(home, '.cargo/bin'),
    join(home, '.local/bin'),
    '/opt/homebrew/bin',
    `/etc/profiles/per-user/${user}/bin`,
    '/nix/var/nix/profiles/default/bin',
    '/usr/local/bin',
    '/usr/bin',
    '/bin',
    '/usr/sbin',
    '/sbin',
  ].join(':');

  mkdirSync(agentsDir, { recursive: true });
  mkdirSync(logsDir, { recursive: true });

  // Run a lightweight check once daily at 10:00 local time. If clean and on
  // main, fast-forward origin/main first so task/app updates are picked up,
  // then let `--if-due <days>` exit immediately until <days> have elapsed since
  // the last successful upload. This survives reboots, sleep, and offline days.
  const runnerScript = [
    'set -eu',
    'if [ "$(git rev-parse --abbrev-ref HEAD 2>/dev/null || true)" = "main" ] && [ -z "$(git status --porcelain 2>/dev/null || true)" ]; then',
    '  git pull --ff-only origin main || true',
    'fi',
    `exec "${miseBin}" run mobile:testflight -- --if-due ${days}`,
  ].join('\n');

  const plist = `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${xmlEscape(AGENT_LABEL)}</string>
  <key>WorkingDirectory</key>
  <string>${xmlEscape(targetRepo)}</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/sh</string>
    <string>-c</string>
    <string>${xmlEscape(runnerScript)}</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>HOME</key>
    <string>${xmlEscape(home)}</string>
    <key>PATH</key>
    <string>${xmlEscape(envPath)}</string>
  </dict>
  <key>StartCalendarInterval</key>
  <dict>
    <key>Hour</key>
    <integer>10</integer>
    <key>Minute</key>
    <integer>0</integer>
  </dict>
  <key>ProcessType</key>
  <string>Background</string>
  <key>StandardOutPath</key>
  <string>${xmlEscape(logPath)}</string>
  <key>StandardErrorPath</key>
  <string>${xmlEscape(logPath)}</string>
</dict>
</plist>
`;

  writeFileSync(plistPath, plist);

  const uid = process.getuid?.();
  if (uid === undefined) {
    fail('Unable to determine current UID for launchctl.');
  }
  const domain = `gui/${uid}`;
  spawnSync('launchctl', ['bootout', domain, plistPath], { stdio: 'ignore' });
  run('launchctl', ['bootstrap', domain, plistPath], { inherit: true });

  console.log(`Installed and loaded LaunchAgent: ${plistPath}`);
  console.log(`Working directory: ${targetRepo}`);
  console.log(`Schedule: checks daily at 10:00, uploads to TestFlight when >= ${days} days since last upload.`);
  console.log(`Log file: ${logPath}`);
}

const opts = parseArgs(process.argv.slice(2));

if (opts.installAgent) {
  installLaunchAgent(opts.agentDays, opts.agentRepo);
  process.exit(0);
}

if (process.platform !== 'darwin') {
  fail('mobile:testflight requires macOS with Xcode.');
}
if (!bundleId) {
  fail('mobile/app.json is missing app.id');
}
if (!team) {
  fail('DEVELOPMENT_TEAM is not set (expected Apple Developer Team ID, e.g. 96RT8K7VDR).');
}

if (opts.ifDueDays !== null) {
  const prev = readUploadState();
  if (prev?.lastUploadedAt) {
    const elapsedDays = (Date.now() - Date.parse(prev.lastUploadedAt)) / (1000 * 60 * 60 * 24);
    if (Number.isFinite(elapsedDays) && elapsedDays < opts.ifDueDays) {
      const remaining = (opts.ifDueDays - elapsedDays).toFixed(1);
      console.log(
        `TestFlight build ${prev.version} (${prev.buildNumber}) uploaded ${elapsedDays.toFixed(1)}d ago; next renewal due in ${remaining}d.`,
      );
      process.exit(0);
    }
  }
  console.log(`TestFlight renewal is due (threshold: ${opts.ifDueDays}d).`);
}

const asc = resolveAscConfig();

if (opts.pull) {
  maybePullMain();
}

const buildNumber = opts.buildNumber || nextBuildNumber();
const version = opts.version;
const modeLabel = opts.validateOnly ? 'Validating' : 'Uploading';
console.log(`${modeLabel} ${appName} (${bundleId}) v${version} (${buildNumber}) for team ${team}...`);

const workDir = mkdtempSync(join(tmpdir(), 'credits-testflight-'));
try {
  const ipaPath = join(workDir, `${appName}.ipa`);
  const buildEnv: NodeJS.ProcessEnv = {
    ...process.env,
    EXACT_VERSION: version,
    EXACT_BUILD_NUMBER: buildNumber,
    EXACT_NON_EXEMPT_ENCRYPTION: 'false',
  };

  console.log('1/3 Building production Exact iOS archive...');
  const build = spawnSync('bun', ['exact.mjs', 'ios', '--device', '--archive', ipaPath, '--unsigned'], {
    cwd: mobileDir,
    env: buildEnv,
    stdio: 'inherit',
  });
  if (build.status !== 0) {
    process.exit(build.status ?? 1);
  }
  if (!existsSync(ipaPath)) {
    fail(`Exact build finished but did not write ${ipaPath}`);
  }

  console.log('2/3 Assembling .xcarchive and verifying Info.plist...');
  const extractedDir = join(workDir, 'extracted');
  mkdirSync(extractedDir, { recursive: true });
  run('ditto', ['-x', '-k', ipaPath, extractedDir]);

  const payloadDir = join(extractedDir, 'Payload');
  const appEntry = readdirSync(payloadDir).find((entry) => entry.endsWith('.app'));
  if (!appEntry) {
    fail(`No .app bundle found inside ${ipaPath}`);
  }
  const builtAppPath = join(payloadDir, appEntry);
  const appPlistPath = join(builtAppPath, 'Info.plist');

  const actualBundleId = readPlistString(appPlistPath, 'CFBundleIdentifier');
  const actualVersion = readPlistString(appPlistPath, 'CFBundleShortVersionString');
  const actualBuild = readPlistString(appPlistPath, 'CFBundleVersion');
  const nonExemptEncryption = readPlistString(appPlistPath, 'ITSAppUsesNonExemptEncryption');

  if (actualBundleId !== bundleId) {
    fail(`Bundle ID mismatch: expected ${bundleId}, got ${actualBundleId}`);
  }
  if (actualVersion !== version || actualBuild !== buildNumber) {
    fail(`Version mismatch: expected ${version} (${buildNumber}), got ${actualVersion} (${actualBuild})`);
  }
  if (nonExemptEncryption !== 'false') {
    fail(`Expected ITSAppUsesNonExemptEncryption=false in Info.plist, got "${nonExemptEncryption}"`);
  }

  const archivePath = join(workDir, `${appName}.xcarchive`);
  const archiveAppsDir = join(archivePath, 'Products', 'Applications');
  const archiveDsymsDir = join(archivePath, 'dSYMs');
  const archivedAppPath = join(archiveAppsDir, appEntry);

  mkdirSync(archiveAppsDir, { recursive: true });
  mkdirSync(archiveDsymsDir, { recursive: true });
  run('ditto', [builtAppPath, archivedAppPath]);

  // Exact places the executable's dSYM beside the .ipa (<stem>.dSYM) and any
  // framework dSYMs in <stem>.dSYMs/.
  const stem = ipaPath.replace(/\.ipa$/, '');
  const appDsymSrc = `${stem}.dSYM`;
  if (existsSync(appDsymSrc)) {
    run('ditto', [appDsymSrc, join(archiveDsymsDir, `${appEntry}.dSYM`)]);
  }
  const frameworkDsymsDir = `${stem}.dSYMs`;
  if (existsSync(frameworkDsymsDir)) {
    for (const entry of readdirSync(frameworkDsymsDir)) {
      if (entry.endsWith('.dSYM')) {
        run('ditto', [join(frameworkDsymsDir, entry), join(archiveDsymsDir, entry)]);
      }
    }
  }

  // Exact's --unsigned bundle carries an unprefixed `application-identifier`.
  // Re-sign ad-hoc with the team prefix so `xcodebuild -exportArchive` matches
  // the App Store provisioning profile during automatic cloud re-signing.
  const entitlementsPath = join(workDir, 'entitlements.plist');
  writeFileSync(
    entitlementsPath,
    `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>application-identifier</key>
  <string>${xmlEscape(`${team}.${bundleId}`)}</string>
  <key>com.apple.developer.team-identifier</key>
  <string>${xmlEscape(team)}</string>
  <key>get-task-allow</key>
  <false/>
</dict>
</plist>
`,
  );
  run('codesign', ['--force', '--sign', '-', '--timestamp=none', '--entitlements', entitlementsPath, archivedAppPath]);

  const creationDate = new Date().toISOString().replace(/\.\d{3}Z$/, 'Z');
  writeFileSync(
    join(archivePath, 'Info.plist'),
    `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>ApplicationProperties</key>
  <dict>
    <key>ApplicationPath</key>
    <string>${xmlEscape(`Applications/${appEntry}`)}</string>
    <key>Architectures</key>
    <array>
      <string>arm64</string>
    </array>
    <key>CFBundleIdentifier</key>
    <string>${xmlEscape(bundleId)}</string>
    <key>CFBundleShortVersionString</key>
    <string>${xmlEscape(version)}</string>
    <key>CFBundleVersion</key>
    <string>${xmlEscape(buildNumber)}</string>
    <key>SigningIdentity</key>
    <string>-</string>
    <key>Team</key>
    <string>${xmlEscape(team)}</string>
  </dict>
  <key>ArchiveVersion</key>
  <integer>2</integer>
  <key>CreationDate</key>
  <date>${creationDate}</date>
  <key>Name</key>
  <string>${xmlEscape(appName)}</string>
  <key>SchemeName</key>
  <string>${xmlEscape(appName)}</string>
</dict>
</plist>
`,
  );

  const exportOptionsPath = join(workDir, 'ExportOptions.plist');
  writeFileSync(
    exportOptionsPath,
    `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>destination</key>
  <string>upload</string>
  <key>method</key>
  <string>${opts.validateOnly ? 'validation' : 'app-store-connect'}</string>
  <key>signingStyle</key>
  <string>automatic</string>
  <key>teamID</key>
  <string>${xmlEscape(team)}</string>
  <key>manageAppVersionAndBuildNumber</key>
  <false/>
  <key>testFlightInternalTestingOnly</key>
  <true/>
  <key>uploadSymbols</key>
  <true/>
</dict>
</plist>
`,
  );

  console.log(
    `3/3 ${opts.validateOnly ? 'Validating with App Store Connect' : 'Uploading to Internal TestFlight'} via xcodebuild -exportArchive...`,
  );
  const exportDir = join(workDir, 'export');
  run(
    'xcodebuild',
    [
      '-exportArchive',
      '-archivePath',
      archivePath,
      '-exportOptionsPlist',
      exportOptionsPath,
      '-exportPath',
      exportDir,
      '-allowProvisioningUpdates',
      '-authenticationKeyPath',
      asc.keyPath,
      '-authenticationKeyID',
      asc.keyId,
      '-authenticationKeyIssuerID',
      asc.issuerId,
    ],
    { inherit: true },
  );

  if (!opts.validateOnly) {
    writeUploadState({
      lastUploadedAt: new Date().toISOString(),
      version,
      buildNumber,
      commit: gitHeadShort(),
    });
    console.log('');
    console.log(`Uploaded ${appName} v${version} (${buildNumber}) to Internal TestFlight.`);
    console.log('ITSAppUsesNonExemptEncryption=false is set, so it will auto-distribute to internal testers once Apple finishes processing (~2-5 min).');
  } else {
    console.log('');
    console.log(`Validated ${appName} v${version} (${buildNumber}) against App Store Connect (not uploaded).`);
  }
} finally {
  rmSync(workDir, { recursive: true, force: true });
}

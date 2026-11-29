// Decides which CI lanes a change needs, from the paths it touches.
import { execFileSync } from 'node:child_process'
import { appendFileSync } from 'node:fs'
import { pathToFileURL } from 'node:url'

const PBXPROJ = 'Pad.xcodeproj/project.pbxproj'

// Files under Tests/ that project.yml names for the UI test target, such as RTF fixtures.
export function uiResourcesOf(projectYml) {
  return [...projectYml.matchAll(/^\s*(?:-\s*)?path:\s*(Tests\/\S+)\s*$/gm)].map((match) => match[1])
}

const escape = (text) => text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')

// `uiResources` are the Tests/ paths the UI tests load; without them only the Swift files directly in
// Tests/ count as unit tests. `pbxprojLines` are the lines the change adds or removes in the generated
// project; without them the project counts as a change to everything.
export function scope(paths, { uiResources, pbxprojLines } = {}) {
  // Nothing here reaches the app: prose, design assets, local records and repository metadata.
  const inert = (path) =>
    /^[^/]+\.md$/.test(path) ||
    path === 'editor/BRIDGE.md' ||
    path === 'editor/.prettierignore' ||
    path === 'LICENSE' ||
    path === '.gitignore' ||
    path === 'scripts/ci-scope.test.mjs' ||
    path === '.infisical.json' ||
    /^(Design|marfa)\//.test(path) ||
    (path.startsWith('.github/') && path !== '.github/workflows/ci.yml')
  // Release and signing tooling that no build or test runs. Only the Scripts lane covers it.
  const toolingOnly = (path) =>
    /^(scripts|ci_scripts)\//.test(path) && path !== 'scripts/ci-scope.mjs'
  // Editor tests and their configuration are not part of the bundle the app loads.
  const editorTestOnly = (path) =>
    /^editor\/(src\/.*\.test\.ts|test\/.*|vitest\.config\.ts)$/.test(path)
  // Unit tests live in the PadTests bundle, which the UI tests neither load nor build.
  const unitTest = (path) =>
    uiResources
      ? path.startsWith('Tests/') &&
        !uiResources.some((resource) => path === resource || path.startsWith(`${resource}/`))
      : /^Tests\/[^/]+\.swift$/.test(path)
  // A new or removed unit test file changes only lines that name it in the generated project.
  const testNames = paths.filter(unitTest).map((path) => path.split('/').at(-1))
  const projectIsUnitOnly =
    Array.isArray(pbxprojLines) &&
    pbxprojLines.length > 0 &&
    pbxprojLines.every((line) =>
      testNames.some((name) => new RegExp(`(?<![\\w.-])${escape(name)}(?![\\w.-])`).test(line)),
    )
  const unitOnly = (path) =>
    unitTest(path) ||
    path === 'TestPlans/Native.xctestplan' ||
    (path === PBXPROJ && projectIsUnitOnly)
  const editor = (path) =>
    path.startsWith('editor/') ||
    path === '.github/workflows/ci.yml' ||
    path === 'scripts/ci-scope.mjs'
  const scripts = (path) =>
    /^(scripts|ci_scripts)\//.test(path) ||
    path === 'project.yml' ||
    path === '.github/workflows/ci.yml'
  const relevant = paths.filter((path) => !inert(path))
  const reachesApp = (path) => !toolingOnly(path) && !editorTestOnly(path)
  return {
    editor: paths.length === 0 || relevant.some(editor),
    scripts: paths.length === 0 || relevant.some(scripts),
    app: paths.length === 0 || relevant.some(reachesApp),
    ui: paths.length === 0 || relevant.some((path) => reachesApp(path) && !unitOnly(path)),
  }
}

const git = (...args) => execFileSync('git', args, { encoding: 'utf8' })

if (
  process.argv[1] &&
  import.meta.url === pathToFileURL(process.argv[1]).href
) {
  const { EVENT, BASE, HEAD, GITHUB_OUTPUT } = process.env
  let result = { editor: true, scripts: true, app: true, ui: true }
  // Manual runs, or missing history, keep every lane.
  if (EVENT === 'pull_request' && BASE && !/^0+$/.test(BASE) && HEAD) {
    const paths = git('diff', '--name-only', '--no-renames', '-z', `${BASE}...${HEAD}`)
      .split('\0')
      .filter(Boolean)
    const pbxprojLines = paths.includes(PBXPROJ)
      ? git('diff', '-U0', '--no-renames', `${BASE}...${HEAD}`, '--', PBXPROJ)
          .split('\n')
          .filter((line) => /^[+-]/.test(line) && !/^(\+\+\+|---) /.test(line))
      : undefined
    result = scope(paths, {
      uiResources: uiResourcesOf(git('show', `${HEAD}:project.yml`)),
      pbxprojLines,
    })
  }
  const lines = Object.entries(result).map(([lane, run]) => `${lane}=${run}`)
  console.log(lines.join('\n'))
  if (GITHUB_OUTPUT) appendFileSync(GITHUB_OUTPUT, `${lines.join('\n')}\n`)
}

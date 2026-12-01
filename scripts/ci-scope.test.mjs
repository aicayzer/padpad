import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { test } from 'node:test'
import { scope, uiResourcesOf } from './ci-scope.mjs'

const lanes = (editor, scripts, app, ui) => ({ editor, scripts, app, ui })
const none = lanes(false, false, false, false)
const all = lanes(true, true, true, true)
const fixtures = ['Tests/Fixtures/textedit-marks.rtf', 'Tests/Fixtures/tm-image-rtfd-text.rtf']

test('prose, design, records and repository metadata run no lane', () => {
  for (const path of [
    'README.md',
    'AGENTS.md',
    'DEVELOPMENT.md',
    'editor/BRIDGE.md',
    'editor/.prettierignore',
    'Design/Screenshots/padpad-markdown.png',
    'marfa/Notes/a.md',
    '.gitignore',
    'scripts/ci-scope.test.mjs',
    '.github/CODEOWNERS',
  ]) {
    assert.deepEqual(scope([path]), none, path)
  }
})

test('application and UI test changes run the app and UI lanes', () => {
  for (const path of ['App/AppDelegate.swift', 'UITests/PadUITests.swift', 'TestPlans/UIShell.xctestplan', 'Config/Signing.xcconfig']) {
    assert.deepEqual(scope([path]), lanes(false, false, true, true), path)
  }
})

test('project.yml runs every lane that reads it', () => {
  assert.deepEqual(scope(['project.yml']), lanes(false, true, true, true))
})

test('unit tests skip the UI lane, including subfolders, plans and fixtures only they load', () => {
  for (const path of [
    'Tests/DocumentTests.swift',
    'Tests/Support/Helper.swift',
    'Tests/Fixtures/word-style.rtf',
    'TestPlans/Native.xctestplan',
  ]) {
    assert.deepEqual(scope([path], { uiResources: fixtures }), lanes(false, false, true, false), path)
  }
})

test('fixtures that the UI tests load still run the UI lane', () => {
  for (const path of fixtures) {
    assert.deepEqual(scope([path], { uiResources: fixtures }), lanes(false, false, true, true), path)
  }
  // Without the list of what the UI tests load, nothing under Tests/ is assumed to be safe.
  assert.deepEqual(scope(['Tests/Fixtures/textedit-marks.rtf']), lanes(false, false, true, true))
})

test('release and signing tooling runs the Scripts lane and no build', () => {
  for (const path of ['scripts/validate-release.sh', 'scripts/render-local-signing.sh', 'scripts/upload-testflight.py', 'ci_scripts/ci_post_clone.sh']) {
    assert.deepEqual(scope([path]), lanes(false, true, false, false), path)
  }
})

test('editor tests run the editor lane and no build', () => {
  for (const path of ['editor/src/facade.test.ts', 'editor/test/setup.ts', 'editor/vitest.config.ts']) {
    assert.deepEqual(scope([path]), lanes(true, false, false, false), path)
  }
})

test('editor sources and configuration run every build because the app bundles them', () => {
  for (const path of ['editor/src/main.ts', 'editor/index.html', 'editor/package.json', 'editor/vite.config.ts', 'editor/tsconfig.json']) {
    assert.deepEqual(scope([path]), lanes(true, false, true, true), path)
  }
})

test('the workflow and the scope script run every lane; an empty change keeps all', () => {
  assert.deepEqual(scope(['.github/workflows/ci.yml']), all)
  assert.deepEqual(scope(['scripts/ci-scope.mjs']), all)
  assert.deepEqual(scope([]), all)
})

test('prose beside code does not hide the code', () => {
  assert.deepEqual(scope(['README.md', 'App/Commands.swift']), lanes(false, false, true, true))
})

test('tests beside application code run the UI lane', () => {
  assert.deepEqual(scope(['Tests/DocumentTests.swift', 'App/Commands.swift']), lanes(false, false, true, true))
  assert.deepEqual(scope(['Tests/DocumentTests.swift', 'editor/src/main.ts']), lanes(true, false, true, true))
})

const added = [
  '+\t\t159EE48E30C034885D134DE3 /* ZzNewTests.swift in Sources */ = {isa = PBXBuildFile; fileRef = B09F2FB59D4E45200CA381CA /* ZzNewTests.swift */; };',
  '+\t\t\t\tB09F2FB59D4E45200CA381CA /* ZzNewTests.swift */,',
]

test('a new unit test file may change the generated project without running the UI lane', () => {
  const paths = ['Tests/ZzNewTests.swift', 'Pad.xcodeproj/project.pbxproj']
  assert.deepEqual(scope(paths, { pbxprojLines: added }), lanes(false, false, true, false))
  // A project change that names no unit test file could change the app or the UI tests.
  assert.deepEqual(scope(paths, { pbxprojLines: [...added, '-\t\t\t\tCURRENT_PROJECT_VERSION = 1;'] }), lanes(false, false, true, true))
  assert.deepEqual(scope(paths, { pbxprojLines: ['+\t\t\t\tOTHER_LDFLAGS = "";'] }), lanes(false, false, true, true))
  assert.deepEqual(scope(paths, { pbxprojLines: [] }), lanes(false, false, true, true))
  assert.deepEqual(scope(paths), lanes(false, false, true, true))
  // A file whose name only contains the test file's name is not that file.
  assert.deepEqual(
    scope(paths, { pbxprojLines: ['+\t\t\t\tB09F2FB59D4E45200CA381CA /* AZzNewTests.swift.bak */,'] }),
    lanes(false, false, true, true),
  )
  // The project alone, with no unit test file beside it, is not explained.
  assert.deepEqual(scope(['Pad.xcodeproj/project.pbxproj'], { pbxprojLines: added }), lanes(false, false, true, true))
})

test('the generated project is read from project.yml, which names the UI test resources', () => {
  const yml = readFileSync(new URL('../project.yml', import.meta.url), 'utf8')
  const resources = uiResourcesOf(yml)
  for (const resource of fixtures) assert.ok(resources.includes(resource), resource)
  assert.ok(resources.every((resource) => resource.startsWith('Tests/')))
})

test('the workflow gives every lane to the roll-up', () => {
  const workflow = readFileSync(new URL('../.github/workflows/ci.yml', import.meta.url), 'utf8')
  const jobs = workflow.slice(workflow.indexOf('\njobs:\n'))
  const declared = [...jobs.matchAll(/^ {2}([a-z]+):\n/gm)].map((match) => match[1])
  const rollUp = workflow.match(/needs: \[([^\]]+)\]\n\s+if: always\(\)/)?.[1].split(',').map((name) => name.trim())
  assert.ok(rollUp, 'the roll-up lists its needs')
  assert.deepEqual([...rollUp].sort(), declared.filter((name) => name !== 'result').sort())
})

test('pushes to main and manual runs keep every lane', () => {
  const run = (event) =>
    execFileSync(process.execPath, [new URL('./ci-scope.mjs', import.meta.url).pathname], {
      encoding: 'utf8',
      env: { ...process.env, EVENT: event, GITHUB_OUTPUT: '' },
    })
  for (const event of ['push', 'workflow_dispatch']) {
    assert.equal(run(event).trim(), 'editor=true\nscripts=true\napp=true\nui=true')
  }
})

#!/usr/bin/env node

import fs from 'node:fs'
import {XMLParser} from 'fast-xml-parser'
import * as core from '@actions/core'
import {glob} from 'glob'
import {analyzeKnip} from './knip.js'
import {analyzeDeptry, analyzeMaven} from './deps.js'

export function findJUnitXmlFiles(dir) {
  const reports = []
  // Focus on standard build artifacts to avoid noise in project root
  const searchPaths = [
    '**/target/surefire-reports/*.xml',
    '**/target/failsafe-reports/*.xml',
    '**/build/test-results/**/*.xml',
    '**/test-results/**/*.xml',
    '**/junit.xml',
    '**/*report.xml'
  ]

  for (const pattern of searchPaths) {
    const files = glob.sync(pattern, {
      cwd: dir,
      absolute: true,
      ignore: ['**/node_modules/**']
    })
    reports.push(...files)
  }
  // De-duplicate if patterns overlap
  return [...new Set(reports)]
}

export function parseJUnitXmlContent(xmlContent) {
  if (!xmlContent || xmlContent.trim().length === 0)
    return {total: 0, failed: 0, skipped: 0}

  let jsonObj
  try {
    const parser = new XMLParser({
      ignoreAttributes: false,
      attributeNamePrefix: ''
    })
    jsonObj = parser.parse(xmlContent)
  } catch (err) {
    core.debug(`Malformed XML content: ${err.message}`)
    return {total: 0, failed: 0, skipped: 0}
  }

  let rawSuites = []
  if (jsonObj && jsonObj.testsuites) {
    const ts = jsonObj.testsuites.testsuite || jsonObj.testsuites.testsuites
    rawSuites = Array.isArray(ts) ? ts : ts ? [ts] : []
  } else if (jsonObj && jsonObj.testsuite) {
    rawSuites = [jsonObj.testsuite]
  }

  const results = {total: 0, failed: 0, skipped: 0}

  rawSuites.forEach(suite => {
    // Some reporters put stats at the suite level, others at the case level
    // We prioritize suite attributes if they exist, otherwise we'd need to count cases (complexity++)
    results.total += parseInt(suite.tests || 0)
    results.failed +=
      parseInt(suite.failures || 0) + parseInt(suite.errors || 0)
    results.skipped += parseInt(suite.skipped || 0)
  })
  return results
}

export function summarizeJUnitXmlFiles(xmlFiles) {
  const testResults = {total: 0, passed: 0, failed: 0, skipped: 0}
  xmlFiles.forEach(file => {
    try {
      const xmlContent = fs.readFileSync(file, 'utf8')
      const parsed = parseJUnitXmlContent(xmlContent)
      testResults.total += parsed.total
      testResults.failed += parsed.failed
      testResults.skipped += parsed.skipped
    } catch (err) {
      core.debug(`Failed to parse XML report ${file}: ${err.message}`)
    }
  })
  testResults.passed =
    testResults.total - testResults.failed - testResults.skipped
  return testResults
}

/**
 * Main entry point for the action/CLI.
 */
async function run() {
  try {
    const dir = core.getInput('working_directory') || '.'
    const depScan = core.getInput('unused_deps')
    const knipOutputFile = core.getInput('knip_output') || 'knip-output.json'
    const deptryOutputFile = 'deptry-output.json'
    const mavenOutputFile = 'dependency-analyze.log'
    const language = core.getInput('language') || 'node'
    const knipSummaryFile = 'knip-summary.txt'

    core.info(`Starting logic for language: ${language} in directory: ${dir}`)

    let stats = {
      unusedFiles: 0,
      unusedDeps: 0,
      unusedDevDeps: 0,
      unusedExports: 0,
      totalIssues: 0
    }

    if (
      depScan !== 'off' &&
      language === 'node' &&
      fs.existsSync(knipOutputFile)
    ) {
      try {
        stats = analyzeKnip(knipOutputFile, dir)
      } catch (error) {
        core.warning(`Failed to analyze Knip output: ${error.message}`)
      }
    }

    // Python (deptry) and Java (Maven dependency:analyze)
    const depTool = {python: 'deptry', java: 'Maven dependency:analyze'}[
      language
    ]
    const depFile = {python: deptryOutputFile, java: mavenOutputFile}[language]
    let depStats = null
    if (depScan !== 'off' && depTool && fs.existsSync(depFile)) {
      try {
        depStats =
          language === 'python'
            ? analyzeDeptry(depFile, dir)
            : analyzeMaven(depFile, dir)
      } catch (error) {
        core.warning(`Failed to analyze ${depTool} output: ${error.message}`)
      }
    }

    let testResults = {total: 0, passed: 0, failed: 0, skipped: 0}
    if (language === 'java' || language === 'python') {
      const reportDir = fs.existsSync(dir) ? dir : '.'
      const xmlFiles = findJUnitXmlFiles(reportDir)
      if (xmlFiles.length > 0) {
        core.info(`Found ${xmlFiles.length} XML test reports.`)
        testResults = summarizeJUnitXmlFiles(xmlFiles)
      }
    }

    const hasKnipIssues = language === 'node' && stats.totalIssues > 0
    const hasDepIssues = hasKnipIssues || (depStats?.totalIssues || 0) > 0
    const testFailSignal = process.env.TEST_FAIL_SIGNAL === 'true'
    const hasTestFailures = testResults.failed > 0 || testFailSignal

    if (process.env.GITHUB_STEP_SUMMARY) {
      const summary = core.summary.addHeading(
        `🔍 ${language.toUpperCase()} Analysis Results`
      )

      if (depStats) {
        const rows = Object.entries(depStats.byCode).map(([k, v]) => [
          k,
          v.toString()
        ])
        summary
          .addHeading(`📦 Dependency Analysis (${depTool})`, 3)
          .addTable([
            ['Category', 'Count'],
            ...rows,
            ['Total', depStats.totalIssues.toString()]
          ])
      }

      if (language === 'node' && depScan !== 'off') {
        summary.addTable([
          ['Category', 'Count'],
          ['Unused files', stats.unusedFiles.toString()],
          ['Unused dependencies', stats.unusedDeps.toString()],
          ['Unused devDependencies', stats.unusedDevDeps.toString()],
          ['Unused exports', stats.unusedExports.toString()]
        ])
        if (fs.existsSync(knipSummaryFile)) {
          const detail = fs.readFileSync(knipSummaryFile, 'utf8')
          const esc = String.fromCharCode(27)
          const ansiRegex = new RegExp(esc + '\\[[0-9;]*[a-zA-Z]', 'g')
          summary
            .addHeading('📋 Knip Full Output', 3)
            .addCodeBlock(detail.replace(ansiRegex, ''))
        }
      }

      if (testResults.total > 0) {
        summary.addHeading('🧪 Test Results', 3).addTable([
          ['Result', 'Count'],
          ['Total Tests', testResults.total.toString()],
          ['✅ Passed', testResults.passed.toString()],
          ['❌ Failed', testResults.failed.toString()],
          ['⏭️ Skipped', testResults.skipped.toString()]
        ])
      }

      if (hasDepIssues || hasTestFailures) {
        summary.addRaw(
          `\n⚠️ **Issues found** - See annotations or check workflow logs for details`
        )
      } else if (testResults.total > 0 || language === 'node') {
        summary.addRaw(`\n✅ **Success**`)
      }
      await summary.write()
    } else {
      // CLI Fallback Output
      const title = `🔍 ${language.toUpperCase()} Analysis Results`
      console.log(`\n${title}`)
      console.log('='.repeat(title.length))

      if (depStats) {
        console.log(`${depTool}: ${depStats.totalIssues} issues found`)
      }

      if (language === 'node') {
        console.log(`Knip: ${stats.totalIssues} issues found`)
        console.log(`  - Unused files: ${stats.unusedFiles}`)
        console.log(`  - Unused dependencies: ${stats.unusedDeps}`)
      }

      if (testResults.total > 0) {
        console.log(`Tests: ${testResults.total} total`)
        console.log(`  - ✅ Passed: ${testResults.passed}`)
        console.log(`  - ❌ Failed: ${testResults.failed}`)
        console.log(`  - ⏭️  Skipped: ${testResults.skipped}`)
      }
    }

    const failures = []
    if (hasKnipIssues && depScan === 'error') {
      failures.push(`Knip found ${stats.totalIssues} unused items.`)
    }
    if (depStats?.totalIssues > 0 && depScan === 'error') {
      failures.push(
        `${depTool} found ${depStats.totalIssues} dependency issues.`
      )
    }

    if (hasTestFailures) {
      failures.push(
        testResults.failed > 0
          ? `${testResults.failed} tests failed in the ${language} project.`
          : `Test commands failed in the ${language} project.`
      )
    }

    if (failures.length > 0) {
      core.setFailed(failures.join(' '))
    }
  } catch (error) {
    core.setFailed(error instanceof Error ? error.message : String(error))
  }
}

if (process.env.NODE_ENV !== 'test') {
  run()
}

// Tools the model can call, answered from a frozen snapshot of real project data so every model sees the same
// numbers. The schemas mirror the aggregate-only tools the app will run on the phone; the executor here is
// evaluation-only. Snapshots live outside the repository (see README).

import { readFileSync, readdirSync } from 'node:fs';
import { join } from 'node:path';

type Table = { columns: string[]; rows: (string | number | null)[][] };
type Snapshot = Record<string, any> & { id: string; name: string; sources: string[] };
type Result = Record<string, unknown>;

const projectParam = { type: 'string', description: 'Project id from list_projects.' };

export const toolSchemas = [
  {
    type: 'function',
    name: 'list_projects',
    description: 'The person\'s projects: connected sources, metric definitions, platforms and the snapshot time.',
    parameters: { type: 'object', properties: {}, additionalProperties: false },
  },
  {
    type: 'function',
    name: 'metric_daily',
    description: 'A metric per UTC day. Breakdown "platform" or "app_version" where the project has it.',
    parameters: {
      type: 'object',
      properties: {
        project: projectParam,
        metric: { type: 'string' },
        from: { type: 'string', description: 'YYYY-MM-DD, inclusive.' },
        to: { type: 'string', description: 'YYYY-MM-DD, inclusive.' },
        breakdown: { type: 'string', enum: ['none', 'platform', 'app_version'] },
      },
      required: ['project', 'metric'],
      additionalProperties: false,
    },
  },
  {
    type: 'function',
    name: 'metric_window',
    description: 'Distinct active users over a whole window (yesterday, last_7_days, previous_7_days, last_28_days), '
      + 'optionally by platform, country or app_version. Country and app_version cover the last two 7-day windows.',
    parameters: {
      type: 'object',
      properties: {
        project: projectParam,
        breakdown: { type: 'string', enum: ['none', 'platform', 'country', 'app_version'] },
      },
      required: ['project'],
      additionalProperties: false,
    },
  },
  {
    type: 'function',
    name: 'retention',
    description: 'Weekly cohorts of new users and how many returned in each following week.',
    parameters: { type: 'object', properties: { project: projectParam }, required: ['project'], additionalProperties: false },
  },
  {
    type: 'function',
    name: 'funnel',
    description: 'A conversion funnel by week, e.g. "paywall_to_purchase".',
    parameters: {
      type: 'object',
      properties: { project: projectParam, name: { type: 'string' } },
      required: ['project', 'name'],
      additionalProperties: false,
    },
  },
  {
    type: 'function',
    name: 'traffic_sources',
    description: 'Web visitors by referring domain and country for one day.',
    parameters: {
      type: 'object',
      properties: { project: projectParam, day: { type: 'string', description: 'YYYY-MM-DD' } },
      required: ['project', 'day'],
      additionalProperties: false,
    },
  },
  {
    type: 'function',
    name: 'purchases_by_plan',
    description: 'Purchases by plan and billing interval, last 7 days against the 7 days before.',
    parameters: { type: 'object', properties: { project: projectParam }, required: ['project'], additionalProperties: false },
  },
  {
    type: 'function',
    name: 'revenue',
    description: 'RevenueCat: the current overview (MRR, active subscriptions, 28-day revenue) and daily revenue, '
      + 'transactions, MRR, active subscriptions, trials, new customers, churn and refunds.',
    parameters: {
      type: 'object',
      properties: {
        project: projectParam,
        from: { type: 'string', description: 'YYYY-MM-DD, inclusive.' },
        to: { type: 'string', description: 'YYYY-MM-DD, inclusive.' },
      },
      required: ['project'],
      additionalProperties: false,
    },
  },
  {
    type: 'function',
    name: 'store',
    description: 'Store ratings or reviews (App Store, Google Play). Reviewer names are never included.',
    parameters: {
      type: 'object',
      properties: { project: projectParam, kind: { type: 'string', enum: ['ratings', 'reviews'] } },
      required: ['project', 'kind'],
      additionalProperties: false,
    },
  },
] as const;

export function loadSnapshots(dir: string): Map<string, Snapshot> {
  const snapshots = new Map<string, Snapshot>();
  for (const file of readdirSync(dir).filter((name) => name.endsWith('.json'))) {
    const data = JSON.parse(readFileSync(join(dir, file), 'utf8'));
    if (data.id && data.name) snapshots.set(data.id, data);
  }
  return snapshots;
}

const unavailable = (detail: string, extra: Result = {}): Result => ({ error: 'not_available', detail, ...extra });

const inRange = (day: unknown, from?: string, to?: string) =>
  typeof day === 'string' && (!from || day >= from) && (!to || day <= to);

function pick(table: Table, columns: string[], keep: (row: Record<string, any>) => boolean = () => true): Table {
  const index = columns.map((name) => table.columns.indexOf(name));
  const rows = table.rows
    .filter((row) => keep(Object.fromEntries(table.columns.map((name, i) => [name, row[i]]))))
    .map((row) => index.map((i) => row[i]));
  return { columns, rows };
}

export function runTool(snapshots: Map<string, Snapshot>, name: string, args: Record<string, any>): Result {
  if (name === 'list_projects') {
    return {
      projects: [...snapshots.values()].map((s) => ({
        id: s.id, name: s.name, description: s.description, sources: s.sources, notConnected: s.notConnected,
        metrics: s.metrics, platforms: s.platforms, snapshotAt: s.snapshotAt, partialDay: s.partialDay,
      })),
    };
  }
  const project = snapshots.get(args.project);
  if (!project) return unavailable(`No project "${args.project}".`, { projects: [...snapshots.keys()] });
  const hasPostHog = project.sources.includes('posthog');

  switch (name) {
    case 'metric_daily': {
      if (!hasPostHog) return unavailable('This project has no PostHog connected.');
      const metric = String(args.metric);
      if (!project.metrics?.[metric]) return unavailable(`Unknown metric "${metric}".`, { metrics: Object.keys(project.metrics) });
      const breakdown = args.breakdown ?? 'none';
      const keepDay = (row: Record<string, any>) => inRange(row.day, args.from, args.to);
      if (breakdown === 'app_version') {
        const table: Table | undefined = project.dailyByAppVersion;
        if (!table?.columns.includes(metric)) return unavailable('No daily app-version breakdown for this metric.');
        return { metric, platform: project.dailyByAppVersion.platform, ...pick(table, ['day', 'app_version', metric], keepDay) };
      }
      const daily: Table = project.daily;
      if (daily.columns.includes('platform')) {
        if (breakdown === 'platform') return { metric, ...pick(daily, ['day', 'platform', metric], keepDay) };
        const totals = new Map<string, number>();
        for (const row of pick(daily, ['day', metric], keepDay).rows) {
          totals.set(String(row[0]), (totals.get(String(row[0])) ?? 0) + Number(row[1]));
        }
        return {
          metric, note: 'Platforms added together for each day.', partialDay: project.partialDay,
          columns: ['day', metric], rows: [...totals],
        };
      }
      if (breakdown === 'platform') {
        if (metric !== 'active_users' || !project.dailyActiveByPlatform) return unavailable('Platform breakdown exists only for active_users.');
        return { metric, partialDay: project.partialDay, ...pick(project.dailyActiveByPlatform, project.dailyActiveByPlatform.columns, keepDay) };
      }
      return { metric, partialDay: project.partialDay, ...pick(daily, ['day', metric], keepDay) };
    }
    case 'metric_window': {
      if (!hasPostHog) return unavailable('This project has no PostHog connected.');
      const breakdown = args.breakdown ?? 'none';
      const windows = project.activeWindows;
      if (breakdown === 'country') return { metric: 'active_users', ...project.byCountry, note: 'Top 15 countries.', windows: windows.windows };
      if (breakdown === 'app_version') {
        return project.byAppVersion ? { ...project.byAppVersion, windows: windows.windows } : unavailable('No app-version breakdown.');
      }
      if (breakdown === 'platform') return { metric: 'active_users', note: windows.note, windows: windows.windows, columns: windows.columns, rows: windows.rows.filter((r: any[]) => r[0] !== 'All') };
      const all = windows.rows.find((r: any[]) => r[0] === 'All');
      if (!all) return unavailable('No all-platform total in this snapshot; ask by platform.');
      return { metric: 'active_users', note: windows.note, windows: windows.windows, columns: windows.columns, rows: [all] };
    }
    case 'retention':
      return project.retention ?? unavailable('No retention data for this project.');
    case 'funnel':
      return project.funnels?.[args.name] ?? unavailable(`No funnel "${args.name}".`, { funnels: Object.keys(project.funnels ?? {}) });
    case 'traffic_sources': {
      const sources = project.trafficSources;
      if (!sources) return unavailable('No traffic source data for this project.');
      if (!sources.availableDays.includes(args.day)) return unavailable('Not in this snapshot.', { availableDays: sources.availableDays });
      return { metric: sources.metric, ...pick(sources, ['referring_domain', 'country', 'visitors'], (row) => row.day === args.day) };
    }
    case 'purchases_by_plan':
      return project.purchasesByPlan ?? unavailable('No purchase data by plan for this project.');
    case 'revenue': {
      const rc = project.revenuecat;
      if (!rc) return unavailable('This project has no RevenueCat connected.');
      return {
        overview: rc.overview, overviewNote: rc.overviewNote, note: rc.dailyNote,
        ...pick(rc.daily, rc.daily.columns, (row) => inRange(row.day, args.from, args.to)),
      };
    }
    case 'store': {
      const data = args.kind === 'ratings' ? project.storeRatings : project.storeReviews;
      return data ?? unavailable(`No store ${args.kind} for this project.`);
    }
    default:
      return unavailable(`Unknown tool "${name}".`);
  }
}

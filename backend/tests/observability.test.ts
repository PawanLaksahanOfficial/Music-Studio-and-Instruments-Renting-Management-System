import { beforeAll, describe, expect, it, vi } from 'vitest';
import request from 'supertest';
import mongoose from 'mongoose';
import ProductRental from '../models/ProductRental';
import { registry, startMetricsServer } from '../utils/metrics';
import { JOBS, runJob } from '../scripts/job';
import { Agent, app, createUser, signIn, useDatabase, xhr } from './helpers';

vi.mock('../utils/aws', () => ({
    sendSMS: vi.fn().mockResolvedValue({ MessageId: 'sms' }),
    sendEmail: vi.fn().mockResolvedValue({ MessageId: 'email' }),
    isEmailConfigured: () => true,
}));

useDatabase('observability_tests');

let admin: Agent;

beforeAll(async () => {
    await createUser('metrics-admin', 'Admin');
    admin = await signIn('metrics-admin');
});

const metricLines = async (name: string) =>
    (await registry.metrics()).split('\n').filter(line => line.startsWith(`${name}{`));

describe('Prometheus metrics', () => {
    it('labels requests with the route pattern, not the raw URL', async () => {
        const id = new mongoose.Types.ObjectId().toString();
        await admin.get(`/api/customers/${id}`).set(xhr);

        const lines = await metricLines('http_server_requests_total');
        expect(lines.some(l => l.includes('route="/api/customers/:id"') && l.includes('method="GET"'))).toBe(true);
        expect(lines.some(l => l.includes(id))).toBe(false);
    });

    it('groups unknown paths under one label so scanners cannot explode cardinality', async () => {
        await request(app).get('/api/no-such-route/abc123').set(xhr);
        await request(app).get('/api/another-random-path').set(xhr);

        const lines = await metricLines('http_server_requests_total');
        expect(lines.some(l => l.includes('route="not_found"') && l.includes('status_code="404"'))).toBe(true);
        expect(lines.some(l => l.includes('no-such-route') || l.includes('another-random-path'))).toBe(false);
    });

    it('does not count health probes', async () => {
        await request(app).get('/healthz');
        await request(app).get('/readyz');

        const lines = await metricLines('http_server_requests_total');
        expect(lines.some(l => l.includes('healthz') || l.includes('readyz'))).toBe(false);
    });

    it('reports database readiness', async () => {
        expect(await metricLines('elvi_database_up')).toEqual(['elvi_database_up{service="elvi-api"} 1']);
    });

    it('serves /metrics only on the internal metrics server', async () => {
        const port = 19464;
        const stop = startMetricsServer(port);
        try {
            const ok = await fetch(`http://127.0.0.1:${port}/metrics`);
            expect(ok.status).toBe(200);
            expect(await ok.text()).toContain('http_server_request_duration_seconds');

            const other = await fetch(`http://127.0.0.1:${port}/admin`);
            expect(other.status).toBe(404);
        } finally {
            await stop();
        }

        const publicRes = await request(app).get('/metrics');
        expect(publicRes.text).not.toContain('http_server_requests_total');
    });
});

describe('CronJob runner', () => {
    const noDb = { connect: async () => undefined, disconnect: async () => undefined };

    it('exposes exactly the scheduled jobs', () => {
        expect(Object.keys(JOBS).sort()).toEqual(['due-reminders', 'mark-overdue']);
    });

    it('fails with exit code 1 for an unknown job', async () => {
        expect(await runJob('drop-database', noDb)).toBe(1);
    });

    it('runs mark-overdue and exits 0', async () => {
        const customer = new mongoose.Types.ObjectId();
        await ProductRental.collection.insertOne({
            rentalId: 'R-TEST-1', customer, items: [], rentalDate: new Date('2026-01-01'), dueDate: new Date('2026-01-02'),
            status: 'Rented', isDeleted: false, remindersSent: [],
        });

        expect(await runJob('mark-overdue', noDb)).toBe(0);
        const rental = await ProductRental.collection.findOne({ rentalId: 'R-TEST-1' });
        expect(rental?.status).toBe('Overdue');
    });

    it('returns exit code 1 when the job throws', async () => {
        const failing = { connect: async () => { throw new Error('db down'); }, disconnect: async () => undefined };
        expect(await runJob('mark-overdue', failing)).toBe(1);
    });
});

import http from 'node:http';
import { Request, RequestHandler } from 'express';
import client from 'prom-client';
import { isDbReady } from '../config/db';
import { logger } from './logger';

export const registry = new client.Registry();
registry.setDefaultLabels({ service: 'elvi-api' });
client.collectDefaultMetrics({ register: registry });

const LABELS = ['method', 'route', 'status_code'] as const;

const requestDuration = new client.Histogram({
    name: 'http_server_request_duration_seconds',
    help: 'Duration of HTTP requests handled by the API, in seconds',
    labelNames: LABELS,
    buckets: [0.01, 0.025, 0.05, 0.1, 0.2, 0.3, 0.5, 1, 2.5, 5],
    registers: [registry],
});

const requestsTotal = new client.Counter({
    name: 'http_server_requests_total',
    help: 'Total HTTP requests handled by the API',
    labelNames: LABELS,
    registers: [registry],
});

new client.Gauge({
    name: 'elvi_database_up',
    help: '1 when the MongoDB connection is ready, otherwise 0',
    registers: [registry],
    collect() {
        this.set(isDbReady() ? 1 : 0);
    },
});

const PROBE_PATHS = new Set(['/healthz', '/readyz']);

export const routeBase = (base: string): RequestHandler => (_req, res, next) => {
    res.locals.routeBase = base;
    next();
};

const routeLabel = (req: Request, base: unknown, statusCode: number) => {
    const pattern = req.route?.path;
    if (typeof pattern === 'string') {
        const prefix = typeof base === 'string' ? base : req.baseUrl;
        return pattern === '/' && prefix ? prefix : `${prefix}${pattern}`;
    }
    return statusCode === 404 ? 'not_found' : 'unmatched';
};

export const metricsMiddleware: RequestHandler = (req, res, next) => {
    if (PROBE_PATHS.has(req.path)) return next();
    const stopTimer = requestDuration.startTimer();
    res.on('finish', () => {
        const labels = {
            method: req.method,
            route: routeLabel(req, res.locals.routeBase, res.statusCode),
            status_code: String(res.statusCode),
        };
        stopTimer(labels);
        requestsTotal.inc(labels);
    });
    next();
};

export const startMetricsServer = (port: number): (() => Promise<void>) => {
    const server = http.createServer((req, res) => {
        if (req.method !== 'GET' || req.url !== '/metrics') {
            res.writeHead(404).end();
            return;
        }
        registry.metrics()
            .then(body => res.writeHead(200, { 'Content-Type': registry.contentType }).end(body))
            .catch(err => {
                logger.error({ err }, 'Failed to collect metrics');
                res.writeHead(500).end();
            });
    });
    server.listen(port, () => logger.info({ port }, 'Metrics server listening'));
    return () => new Promise(resolve => server.close(() => resolve()));
};

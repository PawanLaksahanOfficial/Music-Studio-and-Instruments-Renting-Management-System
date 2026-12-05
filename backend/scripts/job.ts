import { connectDB, disconnectDB } from '../config/db';
import { markOverdueRentals, runDueDateReminders } from '../utils/cronJobs';
import { logger } from '../utils/logger';

export const JOBS: Record<string, () => Promise<unknown>> = {
    'mark-overdue': () => markOverdueRentals(),
    'due-reminders': () => runDueDateReminders(),
};

interface JobDeps {
    connect: () => Promise<void>;
    disconnect: () => Promise<void>;
}

export const runJob = async (
    name: string,
    deps: JobDeps = { connect: () => connectDB(), disconnect: disconnectDB },
): Promise<number> => {
    const job = JOBS[name];
    if (!job) {
        logger.error({ job: name, available: Object.keys(JOBS) }, 'Unknown job');
        return 1;
    }

    const started = Date.now();
    try {
        await deps.connect();
        const result = await job();
        logger.info({ event: 'job.completed', job: name, durationMs: Date.now() - started, result }, 'Job completed');
        return 0;
    } catch (err) {
        logger.error({ event: 'job.failed', job: name, durationMs: Date.now() - started, err }, 'Job failed');
        return 1;
    } finally {
        await deps.disconnect().catch(() => undefined);
    }
};

if (require.main === module) {
    void runJob(process.argv[2] ?? '').then(code => process.exit(code));
}

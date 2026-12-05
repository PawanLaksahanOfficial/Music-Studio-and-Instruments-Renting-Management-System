import { defineConfig } from 'vitest/config';

export default defineConfig({
    test: {
        environment: 'node',
        globalSetup: ['./tests/globalSetup.ts'],
        setupFiles: ['./tests/setup.ts'],
        include: ['tests/**/*.test.ts'],
        // Test files share one in-memory replica set; run them one at a time.
        fileParallelism: false,
        testTimeout: 30_000,
        hookTimeout: 180_000,
        coverage: {
            provider: 'v8',
            reporter: ['text-summary', 'lcov'],
            include: ['**/*.ts'],
            exclude: ['tests/**', 'dist/**', 'coverage/**', 'server.ts', 'scripts/demo.ts', 'scripts/seed*.ts', 'scripts/sample-data.ts', '*.config.*'],
            thresholds: { lines: 72, statements: 68, functions: 66, branches: 51 },
        },
    },
});

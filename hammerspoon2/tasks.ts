export interface Program {
	// full path of the executable
	path: string;
	args?: string[];
	// folder the program is started in
	directory?: string;
}

export interface Result {
	// true when the program ran and exited with 0
	ok: boolean;
	// missing when the program did not start
	exitCode?: number;
	// standard output
	output: string;
	// standard error, or why the program did not start
	message: string;
}

export const Tasks = {
	// Runs program and calls done once with a Result.
	run(program: Program, done: (result: Result) => void): void {
		const text: Record<string, string> = { stdout: "", stderr: "" };
		const task = hs.task.create(
			program.path,
			program.args ?? [],
			(exitCode, exitReason) => {
				if (exitReason === "launchFailed") {
					done({ ok: false, output: "", message: `could not start ${program.path}` });
					return;
				}
				done({ ok: exitCode === 0, exitCode, output: text.stdout, message: text.stderr });
			},
			null,
			(stream, data) => {
				text[stream] += data;
			},
		);
		if (program.directory !== undefined) {
			task.workingDirectory = program.directory;
		}
		task.start();
	},
};

import { requestUrl } from 'obsidian';

export interface NtfyConfig {
	server: string;
	topic: string;
}

export interface ScheduledNotification {
	id: string;
	title: string;
	body: string;
	// Seconds since the epoch.
	at: number;
}

// The shortest delay ntfy accepts.
const MIN_DELAY_SEC = 10;

export async function sendScheduledNotification(
	config: NtfyConfig,
	notification: ScheduledNotification,
): Promise<void> {
	if (notification.at - Date.now() / 1000 < MIN_DELAY_SEC) {
		return;
	}
	await requestUrl({
		url: topicUrl(config),
		method: 'POST',
		body: notification.body,
		headers: {
			Title: notification.title,
			At: String(notification.at),
			'X-Sequence-ID': notification.id,
		},
	});
}

export async function cancelScheduledNotification(
	config: NtfyConfig,
	id: string,
): Promise<void> {
	await requestUrl({
		url: `${topicUrl(config)}/${id}`,
		method: 'DELETE',
	});
}

function topicUrl(config: NtfyConfig): string {
	const server = config.server.trim().replace(/\/+$/, '');
	return `${server}/${encodeURIComponent(config.topic)}`;
}

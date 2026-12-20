// For local display only. Support reports never include free-form text.
export function redactLine(value: string) {
  return String(value ?? '')
    .replace(/[\p{Cc}\u2028\u2029]/gu, ' ')
    .replace(
      /\b[a-z][\w+.-]{0,30}(?::\\?\/\\?\/|%3a%2f%2f)\S+|\/\/\S+|\?[\w%.-]+=\S+/gi,
      '[URL]',
    )
    .replace(/(^|[\s"'(=])\/\S+/g, '$1[PATH]')
    .replace(/\b(?:bearer|basic)\s+\S+/gi, 'MASKED')
    .replace(
      /(\b[\w.-]{0,64}(?:token|secret|password|passwd|authorization|cookie|api[_-]?key|private[_-]?key|auth[_-]?key|uuid|proxy_string|subscription_url)[\w.-]*["']?\s*(?:[:=]\s*|\s+)).*/i,
      '$1MASKED',
    );
}

export function recentLogLines(raw: string, count = 500) {
  return raw
    .split('\n')
    .filter(Boolean)
    .slice(-count)
    .map((line) => redactLine(line.slice(0, 2048)).slice(0, 1024));
}

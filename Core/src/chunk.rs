pub fn chunk_transcript(transcript: &str, max_chars: usize) -> Vec<String> {
    let max_chars = max_chars.max(1);
    let mut chunks = Vec::new();
    let mut current = String::new();

    for block in transcript.split("\n\n") {
        let block = block.trim();
        if block.is_empty() {
            continue;
        }

        let separator_len = if current.is_empty() { 0 } else { 2 };
        if current.chars().count() + separator_len + block.chars().count() <= max_chars {
            if !current.is_empty() {
                current.push_str("\n\n");
            }
            current.push_str(block);
            continue;
        }

        if !current.is_empty() {
            chunks.push(current);
            current = String::new();
        }

        if block.chars().count() <= max_chars {
            current.push_str(block);
            continue;
        }

        for sentence in split_long_text(block, max_chars) {
            if sentence.chars().count() > max_chars {
                if !current.is_empty() {
                    chunks.push(current);
                    current = String::new();
                }
                chunks.extend(split_by_char_limit(&sentence, max_chars));
                continue;
            }

            let separator_len = if current.is_empty() { 0 } else { 1 };
            if current.chars().count() + separator_len + sentence.chars().count() > max_chars
                && !current.is_empty()
            {
                chunks.push(current);
                current = String::new();
            }
            if !current.is_empty() {
                current.push(' ');
            }
            current.push_str(sentence.trim());
        }
    }

    if !current.trim().is_empty() {
        chunks.push(current);
    }

    chunks
}
fn split_long_text(text: &str, max_chars: usize) -> Vec<String> {
    let mut parts = Vec::new();
    let mut current = String::new();

    for sentence in text.split_inclusive(['.', '!', '?', '。', '！', '？']) {
        let sentence = sentence.trim();
        if sentence.is_empty() {
            continue;
        }

        let separator_len = if current.is_empty() { 0 } else { 1 };
        if current.chars().count() + separator_len + sentence.chars().count() <= max_chars {
            if !current.is_empty() {
                current.push(' ');
            }
            current.push_str(sentence);
        } else {
            if !current.is_empty() {
                parts.push(current);
                current = String::new();
            }
            parts.push(sentence.to_string());
        }
    }

    if !current.is_empty() {
        parts.push(current);
    }

    if parts.is_empty() {
        parts.push(text.to_string());
    }

    parts
}

fn split_by_char_limit(text: &str, max_chars: usize) -> Vec<String> {
    let mut chunks = Vec::new();
    let mut current = String::new();

    for ch in text.chars() {
        if current.chars().count() >= max_chars {
            chunks.push(current);
            current = String::new();
        }
        current.push(ch);
    }

    if !current.is_empty() {
        chunks.push(current);
    }

    chunks
}

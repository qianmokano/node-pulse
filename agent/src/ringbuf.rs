use std::collections::VecDeque;

#[derive(Debug, Clone)]
pub struct RingBuffer<T> {
    capacity: usize,
    items: VecDeque<T>,
}

impl<T: Clone> RingBuffer<T> {
    pub fn new(capacity: usize) -> Self {
        let cap = capacity.max(1);
        Self {
            capacity: cap,
            items: VecDeque::with_capacity(cap),
        }
    }

    pub fn push(&mut self, value: T) {
        if self.items.len() == self.capacity {
            self.items.pop_front();
        }
        self.items.push_back(value);
    }

    pub fn len(&self) -> usize {
        self.items.len()
    }

    pub fn is_empty(&self) -> bool {
        self.items.is_empty()
    }

    pub fn last_n(&self, limit: usize) -> Vec<T> {
        if limit == 0 {
            return Vec::new();
        }
        let len = self.items.len();
        let skip = len.saturating_sub(limit);
        self.items.iter().skip(skip).cloned().collect()
    }

    pub fn all(&self) -> Vec<T> {
        self.items.iter().cloned().collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ring_buffer_overwrites_oldest_in_order() {
        let mut rb = RingBuffer::new(3);
        assert!(rb.is_empty());

        for i in 1..=5 {
            rb.push(i);
        }

        assert_eq!(rb.len(), 3);
        assert_eq!(rb.all(), vec![3, 4, 5]);
        assert_eq!(rb.last_n(2), vec![4, 5]);
        assert_eq!(rb.last_n(10), vec![3, 4, 5]);
        assert_eq!(rb.last_n(0), Vec::<i32>::new());
    }
}

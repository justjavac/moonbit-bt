///|
pub const NODE_ID_LENGTH : Int32 = 20

///|
pub const BUCKET_SIZE : Int32 = 8

///|
/// Generates a random 20-byte DHT node id.
pub fn random_node_id() -> Bytes {
  let arr : Array[Byte] = []
  for _ in 0..<5 {
    let v = @random.uint32()
    for shift in [24, 16, 8, 0] {
      arr.push(((v >> shift) & 0xFFU).to_byte())
    }
  }
  Bytes::from_array(arr[:])
}

///|
#derive(Eq, Debug)
pub(all) struct DhtNode {
  id : Bytes
  addr : String
  last_seen : Int64
  failures : Int32
}

///|
pub fn DhtNode::new(id : Bytes, addr : String) -> DhtNode {
  { id, addr, last_seen: 0L, failures: 0, }
}

///|
/// First differing bit position between two ids, from the most significant bit.
/// Returns -1 when the ids are equal. Used as the k-bucket index.
pub fn bucket_index(a : Bytes, b : Bytes) -> Int32 {
  if a.length() != NODE_ID_LENGTH || b.length() != NODE_ID_LENGTH {
    return -1
  }
  for i in 0..<NODE_ID_LENGTH {
    let diff = a[i].to_int() ^ b[i].to_int()
    if diff != 0 {
      for bit in 0..<8 {
        if (diff & (1 << (7 - bit))) != 0 {
          return i * 8 + bit
        }
      }
    }
  }
  -1
}

///|
/// True if `a` is closer to `target` than `b` by XOR metric.
pub fn xor_less(a : Bytes, b : Bytes, target : Bytes) -> Bool {
  for i in 0..<NODE_ID_LENGTH {
    let da = a[i].to_int() ^ target[i].to_int()
    let db = b[i].to_int() ^ target[i].to_int()
    if da != db {
      return da < db
    }
  }
  false
}

///|
/// Sorts nodes in place by ascending XOR distance to `target`.
pub fn sort_nodes_by_distance(nodes : Array[DhtNode], target : Bytes) -> Unit {
  for i in 1..<nodes.length() {
    let current = nodes[i]
    let mut j = i - 1
    while j >= 0 && xor_less(current.id, nodes[j].id, target) {
      nodes[j + 1] = nodes[j]
      j = j - 1
    }
    nodes[j + 1] = current
  }
}

///|
/// Kademlia routing table (160 k-buckets of size 8).
pub(all) struct RoutingTable {
  local_id : Bytes
  buckets : Array[Array[DhtNode]]
}

///|
pub fn RoutingTable::new(local_id : Bytes) -> RoutingTable {
  let buckets : Array[Array[DhtNode]] = []
  for _ in 0..<160 {
    buckets.push([])
  }
  { local_id, buckets, }
}

///|
pub fn RoutingTable::size(self : RoutingTable) -> Int32 {
  let mut n = 0
  for bucket in self.buckets {
    n += bucket.length()
  }
  n
}

///|
/// Inserts or refreshes a node. Returns false if rejected (self, bad id, or full
/// bucket with no stale entry).
pub fn RoutingTable::insert(self : RoutingTable, node : DhtNode) -> Bool {
  if node.id.length() != NODE_ID_LENGTH {
    return false
  }
  if node.id.equal(self.local_id) {
    return false
  }
  let idx = bucket_index(self.local_id, node.id)
  if idx < 0 {
    return false
  }
  let bucket = self.buckets[idx]
  for i in 0..<bucket.length() {
    if bucket[i].id.equal(node.id) {
      bucket[i] = { ..bucket[i], addr: node.addr, failures: 0, }
      return true
    }
    if bucket[i].addr == node.addr {
      // Same endpoint with a new id: replace the old entry.
      bucket[i] = { ..node, failures: 0, }
      return true
    }
  }
  if bucket.length() < BUCKET_SIZE {
    bucket.push(node)
    return true
  }
  // Replace a failed node if any.
  for i in 0..<bucket.length() {
    if bucket[i].failures >= 3 {
      bucket[i] = node
      return true
    }
  }
  false
}

///|
pub fn RoutingTable::remove(self : RoutingTable, addr : String) -> Unit {
  for bucket in self.buckets {
    for i in 0..<bucket.length() {
      if bucket[i].addr == addr {
        ignore(bucket.remove(i))
        return
      }
    }
  }
}

///|
pub fn RoutingTable::mark_failure(self : RoutingTable, addr : String) -> Unit {
  for bucket in self.buckets {
    for i in 0..<bucket.length() {
      if bucket[i].addr == addr {
        bucket[i] = { ..bucket[i], failures: bucket[i].failures + 1, }
        if bucket[i].failures >= 5 {
          ignore(bucket.remove(i))
        }
        return
      }
    }
  }
}

///|
/// Returns up to `limit` nodes closest to `target`.
pub fn RoutingTable::closest(
  self : RoutingTable,
  target : Bytes,
  limit : Int32,
) -> Array[DhtNode] {
  let all : Array[DhtNode] = []
  for bucket in self.buckets {
    for node in bucket {
      all.push(node)
    }
  }
  sort_nodes_by_distance(all, target)
  if all.length() > limit {
    all.truncate(limit)
  }
  all
}

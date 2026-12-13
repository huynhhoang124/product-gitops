# Hàm dùng chung cho các script đo của TV5. Chỉ source, không chạy trực tiếp.
# Cần: bash 4+, GNU date (Linux, Git Bash), curl. Script nào dùng kubectl thì chạy trên k3s-server.

TOOLS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GITOPS_REPO="${GITOPS_REPO:-$(cd "$TOOLS_DIR/.." && pwd)}"
WEB_REPO="${WEB_REPO:-$GITOPS_REPO/../product-web}"
RESULTS_DIR="${RESULTS_DIR:-$TOOLS_DIR/results}"
mkdir -p "$RESULTS_DIR"

die() { echo "LỖI: $*" >&2; exit 1; }
need() { for c in "$@"; do command -v "$c" >/dev/null 2>&1 || die "thiếu lệnh '$c'"; done; }

# Thời gian tính bằng mili giây (epoch). Bash 5 có sẵn EPOCHREALTIME, đỡ phải gọi date mỗi request.
now_ms() {
  if [ -n "${EPOCHREALTIME:-}" ]; then
    local e="${EPOCHREALTIME/[.,]/}"
    echo "${e:0:${#e}-3}"
  else
    date +%s%3N
  fi
}
# mili giây -> giờ dễ đọc
fmt_ms() { date -d "@$(( $1 / 1000 ))" '+%Y-%m-%d %H:%M:%S'; }
# Số giây giữa 2 mốc mili giây, 1 chữ số thập phân
secs() { awk -v a="$1" -v b="$2" 'BEGIN { printf "%.1f", (b - a) / 1000 }'; }

# csv_append <file> <header> <cột 1> <cột 2> ...  (tạo header nếu file chưa có)
csv_append() {
  local file="$1" header="$2"; shift 2
  [ -f "$file" ] || echo "$header" > "$file"
  local IFS=,
  echo "$*" >> "$file"
}

# Mã hóa URL cho tham số query
urlencode() {
  local s="$1" out="" c i
  for (( i = 0; i < ${#s}; i++ )); do
    c="${s:i:1}"
    case "$c" in
      [a-zA-Z0-9.~_-]) out+="$c" ;;
      *) out+=$(printf '%%%02X' "'$c") ;;
    esac
  done
  printf '%s' "$out"
}

# Lấy sha từ JSON {"sha":"..."}
json_sha() { sed -n 's/.*"sha" *: *"\([^"]*\)".*/\1/p'; }

# Thời điểm (mili giây) của commit trong repo git, sau khi fetch
git_commit_ms() {
  local repo="$1" ref="$2" t
  git -C "$repo" fetch -q origin 2>/dev/null || true
  t=$(git -C "$repo" show -s --format=%ct "$ref" 2>/dev/null) || return 1
  echo $(( t * 1000 ))
}

# Commit cuối cùng trên main của product-gitops có đổi <thư mục> (tính cả commit merge PR).
# In "<mili giây> <hash ngắn> <tiêu đề>". Bot CI commit staging xen giữa cũng không làm sai mốc production.
gitops_last_change() {
  git -C "$GITOPS_REPO" fetch -q origin 2>/dev/null || true
  local line
  line=$(git -C "$GITOPS_REPO" log -1 --first-parent --format='%ct %h %s' origin/main -- "$1" 2>/dev/null) || return 1
  [ -n "$line" ] || return 1
  echo "$(( ${line%% *} * 1000 )) ${line#* }"
}

# Gọi API Prometheus trong cụm (không cần port-forward), in JSON
prom_query() {
  kubectl -n monitoring exec deploy/prometheus -c prometheus -- \
    wget -qO- "http://localhost:9090/api/v1/query?query=$(urlencode "$1")"
}

# Giá trị số đầu tiên của kết quả truy vấn (rỗng nếu không có)
prom_value() {
  prom_query "$1" | sed -n 's/.*"value":\[[^],]*,"\([^"]*\)"\].*/\1/p' | head -1
}

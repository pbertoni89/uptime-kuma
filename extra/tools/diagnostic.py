import argparse
import os
import math
from datetime import datetime
import pandas as pd
import matplotlib.pyplot as plt
import matplotlib.dates as mdates
from matplotlib.ticker import MaxNLocator
from sqlalchemy import create_engine, text


def parse_date(date_str):
  current_year = datetime.now().year

  # 1) YYYY-MM-DD hh:mm
  try:
    return datetime.strptime(date_str, "%Y-%m-%d %H:%M")
  except ValueError:
    pass

  # 2) MM-DD hh:mm (prepend current year)
  try:
    parsed = datetime.strptime(date_str, "%m-%d %H:%M")
    return parsed.replace(year=current_year)
  except ValueError:
    pass

  # 3) MM-DD (prepend current year, append 00:00)
  try:
    parsed = datetime.strptime(date_str, "%m-%d")
    return parsed.replace(year=current_year)
  except ValueError:
    pass

  # 4) YYYY-MM-DD (append 00:00)
  try:
    return datetime.strptime(date_str, "%Y-%m-%d")
  except ValueError:
    pass

  raise ValueError(
    f"Invalid date format: '{date_str}'. Allowed formats are: "
    "'YYYY-MM-DD hh:mm', 'MM-DD hh:mm', 'MM-DD', 'YYYY-MM-DD'"
  )


def parse_args():
  parser = argparse.ArgumentParser(
    description="Plot Uptime Kuma ping history based on tags or specific monitors.",
    formatter_class=argparse.RawTextHelpFormatter
  )

  group = parser.add_mutually_exclusive_group(required=True)
  group.add_argument("--tag",
                     help="The tag name to filter monitors by.")
  group.add_argument("--monitor",
                     help="The specific monitor name to fetch. Generates a high-res (2560x1440) plot.")

  parser.add_argument("--date-from",
                      help="Filter data from this date. Allowed formats:\n"
                           "1) YYYY-MM-DD hh:mm\n"
                           "2) MM-DD hh:mm\n"
                           "3) MM-DD\n"
                           "4) YYYY-MM-DD")
  parser.add_argument("--date-to",
                      help="Filter data up to this date. Allowed formats:\n"
                           "1) YYYY-MM-DD hh:mm\n"
                           "2) MM-DD hh:mm\n"
                           "3) MM-DD\n"
                           "4) YYYY-MM-DD")

  parser.add_argument("--db-path", default="sqlite:////tmp/uptime-kuma.db",
                      help="Path to the Uptime Kuma SQLite database.")
  parser.add_argument("--out-dir", default="/tmp/bg_utk/",
                      help="Directory to save the generated plots.")
  parser.add_argument("--single-plot", action="store_true",
                      help="Combine all monitor plots into a single image (only applies when using --tag).")

  return parser.parse_args()


def query_db(args):
  engine = create_engine(args.db_path)

  if args.tag:
    query = """
            SELECT
                m.name AS monitor_name,
                h.time AS time,
                h.ping AS ping,
                h.status AS status
            FROM monitor m
            JOIN monitor_tag mt ON m.id = mt.monitor_id
            JOIN tag t ON t.id = mt.tag_id
            JOIN heartbeat h ON h.monitor_id = m.id
            WHERE t.name = :filter_val
        """
    params = {"filter_val": args.tag}
  else:
    query = """
            SELECT
                m.name AS monitor_name,
                h.time AS time,
                h.ping AS ping,
                h.status AS status
            FROM monitor m
            JOIN heartbeat h ON h.monitor_id = m.id
            WHERE m.name = :filter_val
        """
    params = {"filter_val": args.monitor}

  if args.date_from:
    params["date_from"] = parse_date(args.date_from)
    query += " AND h.time >= :date_from"

  if args.date_to:
    params["date_to"] = parse_date(args.date_to)
    query += " AND h.time <= :date_to"

  query += " ORDER BY h.time ASC"

  with engine.connect() as conn:
    df = pd.read_sql(
      text(query),
      conn,
      params=params,
      parse_dates=["time"]
    )
  return df


def plot_monitor(monitor_name, group_df, out_dir, date_fmt, nbins=60):
  # 2560x1440 resolution at 100 DPI = 25.6 x 14.4 inches
  plt.figure(figsize=(25.6, 14.4), dpi=100)

  plt.plot(group_df["time"], group_df["ping"], color="green", label="Ping (ms)", linewidth=1.5)

  max_ping = group_df["ping"].max()
  fill_ceiling = max_ping + (max_ping * 0.1) if pd.notna(max_ping) else 100

  plt.fill_between(
    group_df["time"],
    0,
    fill_ceiling,
    where=(group_df["status"] == 0),
    color="red",
    alpha=0.3,
    label="Downtime"
  )

  plt.title(f"{monitor_name}")
  plt.xlabel("Time MM-DD hh:mm")
  plt.ylabel("Ping Duration (ms)")
  plt.grid(True, linestyle="--", alpha=0.5)
  plt.legend(loc="upper left")

  plt.gca().xaxis.set_major_locator(MaxNLocator(nbins=nbins))
  plt.gca().xaxis.set_major_formatter(date_fmt)
  plt.xticks(rotation=60)

  plt.tight_layout()

  safe_filename = "".join(c if c.isalnum() else "_" for c in monitor_name)
  save_path = os.path.join(out_dir, f"{safe_filename}.png")

  plt.savefig(save_path)
  plt.close()

  print(f"Successfully generated 2560x1440 plot for '{monitor_name}' -> {save_path}")


def plot_tags(grouped, tag_name, single_plot, out_dir, date_fmt):
  if single_plot:
    num_monitors = len(grouped)
    cols = min(num_monitors, 4)
    rows = math.ceil(num_monitors / cols)

    fig, axes = plt.subplots(rows, cols, figsize=(cols * 6, rows * 4), squeeze=False)
    axes = axes.flatten()

    for i, (monitor_name, group_df) in enumerate(grouped):
      ax = axes[i]

      ax.plot(group_df["time"], group_df["ping"], color="green", label="Ping (ms)", linewidth=1.5)

      max_ping = group_df["ping"].max()
      fill_ceiling = max_ping + (max_ping * 0.1) if pd.notna(max_ping) else 100

      ax.fill_between(
        group_df["time"],
        0,
        fill_ceiling,
        where=(group_df["status"] == 0),
        color="red",
        alpha=0.3,
        label="Downtime"
      )

      ax.set_title(f"{monitor_name}")
      ax.set_xlabel("Time MM-DD hh:mm")
      ax.set_ylabel("Ping Duration (ms)")
      ax.grid(True, linestyle="--", alpha=0.5)
      ax.legend(loc="upper left")

      ax.xaxis.set_major_locator(MaxNLocator(nbins=12))
      ax.xaxis.set_major_formatter(date_fmt)
      ax.tick_params(axis='x', labelrotation=60)

    for j in range(num_monitors, len(axes)):
      fig.delaxes(axes[j])

    plt.tight_layout()

    safe_tagname = "".join(c if c.isalnum() else "_" for c in tag_name)
    save_path = os.path.join(out_dir, f"combined_{safe_tagname}_monitors.png")
    fig.savefig(save_path)
    plt.close(fig)

    print(f"Successfully generated combined plot for {num_monitors} monitors -> {save_path}")

  else:
    for monitor_name, group_df in grouped:
      plt.figure(figsize=(12, 6))

      plt.plot(group_df["time"], group_df["ping"], color="green", label="Ping (ms)", linewidth=1.5)

      max_ping = group_df["ping"].max()
      fill_ceiling = max_ping + (max_ping * 0.1) if pd.notna(max_ping) else 100

      plt.fill_between(
        group_df["time"],
        0,
        fill_ceiling,
        where=(group_df["status"] == 0),
        color="red",
        alpha=0.3,
        label="Downtime"
      )

      plt.title(f"{monitor_name}")
      plt.xlabel("Time MM-DD hh:mm")
      plt.ylabel("Ping Duration (ms)")
      plt.grid(True, linestyle="--", alpha=0.5)
      plt.legend(loc="upper left")

      plt.gca().xaxis.set_major_locator(MaxNLocator(nbins=12))
      plt.gca().xaxis.set_major_formatter(date_fmt)
      plt.xticks(rotation=60)

      plt.tight_layout()

      safe_filename = "".join(c if c.isalnum() else "_" for c in monitor_name)
      save_path = os.path.join(out_dir, f"{safe_filename}.png")

      plt.savefig(save_path)
      plt.close()

      print(f"Successfully generated plot for '{monitor_name}' -> {save_path}")


def plot(args, df):
  if df.empty:
    filter_type = "tag" if args.tag else "monitor"
    filter_val = args.tag if args.tag else args.monitor
    print(f"No data found for {filter_type}: '{filter_val}' within the given parameters.")
    return

  os.makedirs(args.out_dir, exist_ok=True)
  grouped = list(df.groupby("monitor_name"))
  date_fmt = mdates.DateFormatter('%m-%d %H:%M')

  if args.monitor:
    monitor_name, group_df = grouped[0]
    plot_monitor(monitor_name, group_df, args.out_dir, date_fmt)
  elif args.tag:
    plot_tags(grouped, args.tag, args.single_plot, args.out_dir, date_fmt)


def main():
  args = parse_args()
  df = query_db(args)
  plot(args, df)


if __name__ == "__main__":
  main()

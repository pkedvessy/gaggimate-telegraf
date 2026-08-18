state = {
    "active": False,
    "start_time": 0,
    "profile": "",
    "profile_uid": "",
    "target_weight": 0.0,
    "target_pressure": 0.0,
    "target_temperature": 0.0,
    "total_duration_target": 0.0,
    "total_volume_target": 0.0,
    "sample_count": 0,
    "pressure_sum": 0.0,
    "pressure_max": 0.0,
    "flow_sum": 0.0,
    "flow_max": 0.0,
    "output_weight": 0.0,
}


def apply(metric):
    active = metric.fields.get("process_active", 0) == 1
    process_state = metric.fields.get("process_state", "")

    # Start of shot
    # Only a BREW process can start a shot.
    if active and process_state == "brew" and not state["active"]:
        state["active"] = True
        state["start_time"] = metric.time
        state["profile"] = metric.tags.get("profile", "")
        state["profile_uid"] = metric.tags.get("profile_uid", "")
        state["target_weight"] = metric.fields.get("process_target", 0.0)
        state["target_pressure"] = metric.fields.get("target_pressure", 0.0)
        state["target_temperature"] = metric.fields.get("target_temperature", 0.0)
        state["total_duration_target"] = metric.fields.get("total_duration_target", 0.0)
        state["total_volume_target"] = metric.fields.get("total_volume_target", 0.0)

        state["sample_count"] = 0
        state["pressure_sum"] = 0.0
        state["pressure_max"] = 0.0
        state["flow_sum"] = 0.0
        state["flow_max"] = 0.0
        state["output_weight"] = 0.0

    # Accumulate shot telemetry
    # Only accumulate while the active process is BREW.
    if active and state["active"] and process_state == "brew":
        pressure = metric.fields.get("pressure", 0.0)
        flow = metric.fields.get("flow", 0.0)
        weight = metric.fields.get("scale_weight", 0.0)

        state["sample_count"] += 1
        state["pressure_sum"] += pressure
        state["flow_sum"] += flow

        if pressure > state["pressure_max"]:
            state["pressure_max"] = pressure

        if flow > state["flow_max"]:
            state["flow_max"] = flow

        state["output_weight"] = weight

        return metric

    # Shot finished
    # A shot is finished when the BREW process becomes inactive.
    if not active and state["active"]:
        duration = metric.fields.get("process_elapsed", 0)

        output_weight = metric.fields.get(
            "scale_weight",
            state["output_weight"]
        )

        shot = Metric("gaggimate_shots")
        shot.time = metric.time

        if state["profile"] != "":
            shot.tags["profile"] = state["profile"]

        if state["profile_uid"] != "":
            shot.tags["profile_uid"] = state["profile_uid"]

        shot.fields["shot_id"] = str(state["start_time"])
        shot.fields["duration_ms"] = duration
        shot.fields["target_weight"] = state["target_weight"]
        shot.fields["target_pressure"] = state["target_pressure"]
        shot.fields["target_temperature"] = state["target_temperature"]
        shot.fields["total_duration_target"] = state["total_duration_target"]
        shot.fields["total_volume_target"] = state["total_volume_target"]
        shot.fields["output_weight"] = output_weight

        if state["sample_count"] > 0:
            shot.fields["avg_pressure"] = (
                state["pressure_sum"] / state["sample_count"]
            )
            shot.fields["avg_flow"] = (
                state["flow_sum"] / state["sample_count"]
            )
        else:
            shot.fields["avg_pressure"] = 0.0
            shot.fields["avg_flow"] = 0.0

        shot.fields["max_pressure"] = state["pressure_max"]
        shot.fields["max_flow"] = state["flow_max"]

        # Reset state
        state["active"] = False
        state["start_time"] = 0
        state["profile"] = ""
        state["profile_uid"] = ""
        state["target_weight"] = 0.0
        state["target_pressure"] = 0.0
        state["target_temperature"] = 0.0
        state["total_duration_target"] = 0.0
        state["total_volume_target"] = 0.0
        state["sample_count"] = 0
        state["pressure_sum"] = 0.0
        state["pressure_max"] = 0.0
        state["flow_sum"] = 0.0
        state["flow_max"] = 0.0
        state["output_weight"] = 0.0

        return [metric, shot]

    return metric

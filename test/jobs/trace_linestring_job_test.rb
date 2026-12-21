# frozen_string_literal: true

require "test_helper"

class TraceLinestringJobTest < ActiveJob::TestCase
  START_TIME = Time.utc(2026, 1, 1)

  def test_track_with_several_points_becomes_a_linestring
    trace = import_points(points(3))

    assert_equal [["ST_LineString", 3]], segments(trace)

    segment = GpxTrack.find_by(:gpx_id => trace.id)

    assert_equal START_TIME, segment.started_at
    assert_equal START_TIME + 2, segment.ended_at
  end

  def test_track_with_one_point_becomes_a_point
    trace = import_points(points(1))

    assert_equal [["ST_Point", 1]], segments(trace)

    segment = GpxTrack.find_by(:gpx_id => trace.id)

    assert_equal START_TIME, segment.started_at
    assert_equal segment.started_at, segment.ended_at
  end

  def test_coordinates_are_saved_in_degrees
    trace = import_points([[0, 12.3456789, -77.0123456, START_TIME, 100.5],
                           [0, 12.3456790, -77.0123455, START_TIME + 1, 101.5]])

    lon, lat, altitude, time = first_point(trace)

    assert_in_delta(-77.0123456, lon, 0.0000001)
    assert_in_delta(12.3456789, lat, 0.0000001)
    assert_in_delta(100.5, altitude, 0.001)
    assert_equal(START_TIME.to_i, time)
  end

  def test_each_track_gets_its_own_row
    trace = import_points(points(2, 0) + points(2, 1))

    assert_equal [0, 1], trace.gpx_tracks.order(:trackid).pluck(:trackid)
  end

  def test_track_is_split_into_segments
    trace = with_settings(:max_points_per_track_segment => 2) do
      import_points(points(5))
    end

    assert_equal [["ST_LineString", 2], ["ST_LineString", 2], ["ST_Point", 1]], segments(trace)
    assert_equal [0, 1, 2], trace.gpx_tracks.order(:segment).pluck(:segment)
  end

  def test_track_is_split_at_a_big_jump
    # The second group is one degree north, about 111 km away.
    trace = import_points(points(2) + points(3, 0, 10, :latitude => 2))

    assert_equal [["ST_LineString", 2], ["ST_LineString", 3]], segments(trace)
  end

  def test_points_are_counted_again_after_a_jump
    trace = with_settings(:max_points_per_track_segment => 2) do
      import_points(points(3) + points(3, 0, 10, :latitude => 2))
    end

    assert_equal [["ST_LineString", 2], ["ST_Point", 1], ["ST_LineString", 2], ["ST_Point", 1]], segments(trace)
    assert_equal [0, 1, 2, 3], trace.gpx_tracks.order(:segment).pluck(:segment)
  end

  def test_track_is_split_by_length
    # Five points 0.05 degrees apart, about 5.5 km each.
    trace = with_settings(:max_track_segment_length => 12_000) do
      import_points(points(5, :spacing => 0.05))
    end

    assert_equal [["ST_LineString", 3], ["ST_LineString", 2]], segments(trace)
  end

  def test_old_segments_are_replaced
    trace = import_points(points(3))
    import_points(points(3) + points(2, 0, 3), trace)

    assert_equal [["ST_LineString", 5]], segments(trace)
  end

  def test_traces_of_any_visibility_are_converted
    %w[identifiable trackable public private].each do |visibility|
      trace = create(:trace, :without_validations, :inserted => false, :visibility => visibility)
      import_points(points(2), trace)

      assert_equal 1, trace.gpx_tracks.count, "#{visibility} trace was not converted"
    end
  end

  private

  # Points one step north of each other, as [trackid, latitude, longitude, time].
  # spacing is the step in degrees.
  def points(count, trackid = 0, offset = 0, latitude: 1, spacing: 0)
    Array.new(count) do |index|
      [trackid,
       latitude + (spacing * index) + ((offset + index).to_f / GeoRecord::SCALE),
       1 + ((offset + index).to_f / GeoRecord::SCALE),
       START_TIME + offset + index]
    end
  end

  # Imports a GPX file with these points into the trace. Each point is
  # [trackid, latitude, longitude, time] and can have an altitude at the end.
  def import_points(points, trace = create(:trace, :inserted => false))
    tracks = points.group_by(&:first)
    gpx = +'<?xml version="1.0" encoding="UTF-8"?><gpx version="1.0" xmlns="http://www.topografix.com/GPX/1/0"><trk>'

    (0..tracks.keys.max).each do |trackid|
      gpx << "<trkseg>"
      tracks.fetch(trackid, []).each do |_, latitude, longitude, time, altitude|
        gpx << format('<trkpt lat="%<lat>.7f" lon="%<lon>.7f">', :lat => latitude, :lon => longitude)
        gpx << "<ele>#{altitude}</ele>" if altitude
        gpx << "<time>#{time.xmlschema}</time></trkpt>"
      end
      gpx << "</trkseg>"
    end

    gpx << "</trk></gpx>"

    trace.file.attach(:io => StringIO.new(gpx), :filename => "points.gpx", :content_type => "application/gpx+xml")
    trace.import
    trace
  end

  # Geometry type and number of points of every segment, in segment order.
  def segments(trace)
    GpxTrack.where(:gpx_id => trace.id)
            .order(:trackid, :segment)
            .pluck(Arel.sql("ST_GeometryType(geom)"), Arel.sql("ST_NPoints(geom)"))
  end

  # Longitude, latitude, altitude and time of the first point of a trace.
  def first_point(trace)
    GpxTrack.where(:gpx_id => trace.id)
            .pick(Arel.sql("ST_X(ST_PointN(geom, 1))"), Arel.sql("ST_Y(ST_PointN(geom, 1))"),
                  Arel.sql("ST_Z(ST_PointN(geom, 1))"), Arel.sql("ST_M(ST_PointN(geom, 1))"))
  end
end
